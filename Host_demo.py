#!/usr/bin/env python3

"""
Démonstrateur Trivium FPGA Basys 3.

Protocole PC -> FPGA :

A5 | MODE | KEY(10) | IV(10) | LEN_H | LEN_L | DATA(N)

MODE :
01 = ×1
08 = ×8
10 = ×16
20 = ×32
40 = ×64

La FPGA retourne N octets chiffrés.
"""

import argparse
import secrets
import sys
import time
from typing import Tuple

try:
    import serial

except ImportError:

    print("Dependance manquante : pyserial")
    print("Installe-la avec : python -m pip install pyserial")

    raise SystemExit(1)


SYNC = 0xA5

BAUD_RATE = 115200

FACTORS = (1, 8, 16, 32, 64)

FACTOR_CODES = {
    1: 0x01,
    8: 0x08,
    16: 0x10,
    32: 0x20,
    64: 0x40
}

WARMUP_ROUNDS = 1152


def banner():

    print("\n" + "=" * 66)
    print("                 TRIVIUM  |  BASYS 3  |  UART")
    print("=" * 66)


def choose_factor():

    print("\n[ ARCHITECTURE ]")

    descriptions = {
        1: "Séquentielle       — 1 bit/cycle",
        8: "Parallèle          — 8 bits/cycle",
        16: "Parallèle          — 16 bits/cycle",
        32: "Parallèle          — 32 bits/cycle",
        64: "Parallèle          — 64 bits/cycle"
    }

    for index, factor in enumerate(FACTORS, 1):

        print(f"  {index}. {descriptions[factor]}")

    while True:

        choice = input("Sélection [1-5] : ").strip()

        if choice in {str(i) for i in range(1, 6)}:

            return FACTORS[int(choice) - 1]

        print("Choix invalide. Sélectionne une valeur de 1 à 5.")


def read_message():

    print("\n[ MESSAGE À CHIFFRER / DÉCHIFFRER ]")

    print("  1. Texte UTF-8")
    print("  2. Hexadécimal")
    print("  3. Binaire (groupes de 8 bits)")

    while True:

        choice = input("Format [1-3] : ").strip()

        try:

            if choice == "1":

                value = input("Message : ")
                data = value.encode("utf-8")

            elif choice == "2":

                value = input(
                    "Message hex (ex. 68656c6c6f) : "
                ).strip().replace(" ", "")

                if len(value) % 2:

                    raise ValueError(
                        "Le nombre de chiffres hexadécimaux doit être pair."
                    )

                data = bytes.fromhex(value)

            elif choice == "3":

                value = input(
                    "Bits (ex. 01101000 01101001) : "
                ).strip().replace(" ", "")

                if not value or any(bit not in "01" for bit in value):

                    raise ValueError(
                        "Utilise uniquement les caractères 0 et 1."
                    )

                if len(value) % 8:

                    raise ValueError(
                        "La longueur binaire doit être un multiple de 8."
                    )

                data = int(value, 2).to_bytes(
                    len(value) // 8,
                    "big"
                )

            else:

                print("Choisis 1, 2 ou 3.")
                continue

            if not data:

                raise ValueError("Le message ne peut pas être vide.")

            if len(data) > 65535:

                raise ValueError(
                    "La taille maximale est de 65535 octets."
                )

            return data

        except (ValueError, UnicodeError) as exc:

            print(f"Entrée invalide : {exc}")


def read_key_or_iv(label):

    while True:

        value = input(
            f"{label} — 20 caractères hex (Entrée = aléatoire) : "
        ).strip().replace(" ", "")

        if not value:

            generated = secrets.token_bytes(10)

            print(f"  Généré : {generated.hex()}")

            return generated

        if len(value) == 20:

            try:

                return bytes.fromhex(value)

            except ValueError:

                pass

        print(
            "  Valeur incorrecte : "
            "il faut exactement 20 caractères hexadécimaux."
        )


def read_exact(ser, size, timeout_s):

    deadline = time.monotonic() + timeout_s

    received = bytearray()

    while len(received) < size:

        if time.monotonic() >= deadline:
            break

        chunk = ser.read(size - len(received))

        if chunk:

            received.extend(chunk)

    return bytes(received)


def fpga_crypt(
    ser,
    factor,
    key,
    iv,
    message
) -> Tuple[bytes, float]:

    if factor not in FACTOR_CODES:

        raise ValueError(
            "Facteur de parallélisation non supporté."
        )

    if len(key) != 10 or len(iv) != 10:

        raise ValueError(
            "La clé et l'IV doivent faire 10 octets chacun."
        )

    if not 1 <= len(message) <= 65535:

        raise ValueError(
            "La longueur du message doit être comprise entre 1 et 65535 octets."
        )

    frame = (

        bytes((
            SYNC,
            FACTOR_CODES[factor]
        ))

        + key

        + iv

        + len(message).to_bytes(2, "big")

        + message
    )

    ser.reset_input_buffer()

    ser.write(frame)

    ser.flush()

    timeout_s = max(
        3.0,
        (len(message) * 10 * 2 / BAUD_RATE) + 2.0
    )

    started = time.perf_counter()

    result = read_exact(
        ser,
        len(message),
        timeout_s
    )

    elapsed_ms = (
        time.perf_counter() - started
    ) * 1000.0

    if len(result) != len(message):

        raise TimeoutError(

            f"Réponse incomplète : "
            f"{len(result)}/{len(message)} octets reçus. "

            "Vérifie le bitstream, le protocole UART "
            "et le facteur sélectionné."
        )

    return result, elapsed_ms


def printable(data):

    try:

        return data.decode("utf-8")

    except UnicodeDecodeError:

        return "<données non UTF-8>"


def show_results(
    factor,
    key,
    iv,
    plaintext,
    ciphertext,
    elapsed_ms
):

    keystream = bytes(
        a ^ b
        for a, b in zip(plaintext, ciphertext)
    )

    warmup_cycles = WARMUP_ROUNDS // factor

    warmup_us = warmup_cycles / 100.0

    print("\n" + "─" * 66)

    print("                         RÉSULTATS")

    print("─" * 66)

    print(
        f"Architecture       : "
        f"{'séquentielle' if factor == 1 else 'parallèle'} ×{factor}"
    )

    print(
        f"Warmup théorique   : "
        f"{warmup_cycles} cycles ({warmup_us:.3f} µs à 100 MHz)"
    )

    print(f"Clé K              : {key.hex()}")

    print(f"IV                 : {iv.hex()}")

    print(f"Message clair      : {printable(plaintext)}")

    print(f"Clair (hex)        : {plaintext.hex()}")

    print(f"Keystream (hex)    : {keystream.hex()}")

    print(f"Chiffré (hex)      : {ciphertext.hex()}")

    print(f"Chiffré (texte)    : {printable(ciphertext)}")

    print(f"Temps UART + FPGA  : {elapsed_ms:.3f} ms")

    print("\nKeystream binaire :")

    print(
        " ".join(
            f"{byte:08b}"
            for byte in keystream
        )
    )

    print("\nMessage chiffré binaire :")

    print(
        " ".join(
            f"{byte:08b}"
            for byte in ciphertext
        )
    )

    print("─" * 66)

    print("  ✓ TRANSACTION TERMINÉE")

    print(
        "  Note : le keystream est calculé côté PC par XOR(clair, chiffré)."
    )

    print("─" * 66)


def main():

    global BAUD_RATE

    parser = argparse.ArgumentParser(
        description="Démonstrateur Trivium FPGA Basys 3"
    )

    parser.add_argument(
        "port",
        nargs="?",
        default="COM6",
        help="Port série, ex. COM6"
    )

    parser.add_argument(
        "--baud",
        type=int,
        default=BAUD_RATE,
        help="Débit UART (défaut : 115200)"
    )

    args = parser.parse_args()

    BAUD_RATE = args.baud

    banner()

    print(f"Port série : {args.port}")
    print(f"Baud rate  : {BAUD_RATE}")

    print(
        "Protocole  : A5 | MODE | KEY | IV | LEN | DATA"
    )

    try:

        with serial.Serial(
            args.port,
            BAUD_RATE,
            timeout=0.25,
            write_timeout=3
        ) as ser:

            time.sleep(0.15)

            ser.reset_input_buffer()
            ser.reset_output_buffer()

            print("\nConnexion série établie.")

            while True:

                banner()

                factor = choose_factor()

                plaintext = read_message()

                print("\n[ PARAMÈTRES CRYPTOGRAPHIQUES ]")

                key = read_key_or_iv("Clé secrète K")

                iv = read_key_or_iv("Vecteur IV")

                print("\n[ RÉCAPITULATIF AVANT ENVOI ]")

                print(f"Mode       : ×{factor}")

                print(f"Message    : {printable(plaintext)}")

                print(
                    f"Taille     : {len(plaintext)} octets / "
                    f"{len(plaintext) * 8} bits"
                )

                print(f"Clé        : {key.hex()}")

                print(f"IV         : {iv.hex()}")

                confirm = input(
                    "\nEnvoyer cette trame au FPGA ? [O/n] : "
                ).strip().lower()

                if confirm in ("n", "non"):

                    print("Transaction annulée côté PC.")

                    continue

                print("\nTransmission en cours...")

                try:

                    ciphertext, elapsed_ms = fpga_crypt(
                        ser,
                        factor,
                        key,
                        iv,
                        plaintext
                    )

                    show_results(
                        factor,
                        key,
                        iv,
                        plaintext,
                        ciphertext,
                        elapsed_ms
                    )

                except (
                    TimeoutError,
                    serial.SerialException,
                    ValueError
                ) as exc:

                    print(f"\nERREUR : {exc}")

                    print(
                        "Après une trame interrompue, "
                        "réinitialise la FPGA avant un nouvel essai."
                    )

                again = input(
                    "\nNouvelle transaction ? [O/n] : "
                ).strip().lower()

                if again in ("n", "non", "q", "quit"):

                    break

    except serial.SerialException as exc:

        print(
            f"\nImpossible d'ouvrir {args.port} : {exc}"
        )

        return 2

    except KeyboardInterrupt:

        print("\nArrêt demandé par l'utilisateur.")

        return 130

    print("\nFin du démonstrateur. À bientôt !")

    return 0


if __name__ == "__main__":

    raise SystemExit(main())