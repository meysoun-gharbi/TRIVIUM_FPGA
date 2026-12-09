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

# =============================================================================
# PARCOURS DES DONNÉES (vue d'ensemble)
#
#   1. L'utilisateur choisit le facteur, saisit le message (texte, hexa ou
#      binaire), puis la clé et l'IV (ou les laisse générer au hasard).
#        -> choose_factor(), read_message(), read_key_or_iv()
#   2. Le script assemble la trame A5 | MODE | KEY | IV | LEN | DATA.
#        -> fpga_crypt()
#   3. La trame est envoyée sur le port série (USB-UART de la Basys 3).
#      Côté FPGA : le récepteur UART reconstitue les octets, le Wrapper
#      les décode et les donne au cœur Trivium, qui chiffre le message.
#   4. Le FPGA renvoie N octets chiffrés, que le script lit.
#        -> read_exact()
#   5. Le script affiche les résultats et recalcule le keystream
#      Z = clair XOR chiffré (le FPGA ne renvoie pas Z directement).
#        -> show_results()
#
# Usage : python Host_demo.py [PORT] [--baud DEBIT]
#         ex. : python Host_demo.py COM6
# =============================================================================

import argparse   # lecture des arguments de la ligne de commande (port, débit)
import secrets    # génération aléatoire sûre (clé et IV aléatoires)
import sys
import time       # mesure du temps et délais d'attente
from typing import Tuple

# pyserial est la seule bibliothèque externe : elle donne accès au port série.
# Si elle n'est pas installée, on l'indique clairement et on quitte.
try:
    import serial

except ImportError:

    print("Dependance manquante : pyserial")
    print("Installe-la avec : python -m pip install pyserial")

    raise SystemExit(1)


# -----------------------------------------------------------------------------
# Constantes du protocole (doivent correspondre au VHDL)
# -----------------------------------------------------------------------------

# Octet de début de trame (SYNC_BYTE dans le Wrapper).
SYNC = 0xA5

# Débit de la liaison série (BAUD dans le Wrapper). Peut être changé
# par l'option --baud, mais doit rester égal à celui du FPGA.
BAUD_RATE = 115200

# Facteurs de parallélisation proposés à l'utilisateur.
FACTORS = (1, 8, 16, 32, 64)

# Code envoyé dans le champ MODE pour chaque facteur. Ce sont les seules
# valeurs acceptées par le Wrapper (état S_MODE).
FACTOR_CODES = {
    1: 0x01,
    8: 0x08,
    16: 0x10,
    32: 0x20,
    64: 0x40
}

# Nombre de rounds d'initialisation de Trivium (utilisé seulement pour
# afficher la durée théorique du warmup).
WARMUP_ROUNDS = 1152


def banner():
    # Affiche l'en-tête du programme.

    print("\n" + "=" * 66)
    print("                 TRIVIUM  |  BASYS 3  |  UART")
    print("=" * 66)


def choose_factor():
    # Demande à l'utilisateur le facteur de parallélisation (menu 1 à 5)
    # et renvoie la valeur choisie : 1, 8, 16, 32 ou 64.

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

    # On redemande tant que la saisie n'est pas un chiffre de 1 à 5.
    while True:

        choice = input("Sélection [1-5] : ").strip()

        if choice in {str(i) for i in range(1, 6)}:

            return FACTORS[int(choice) - 1]

        print("Choix invalide. Sélectionne une valeur de 1 à 5.")


def read_message():
    # Demande le message à chiffrer et le renvoie sous forme d'octets (bytes).
    # Trois formats de saisie possibles :
    #   1. texte  : encodé en UTF-8 (un caractère accentué = plusieurs octets)
    #   2. hexa   : "68656c6c6f" -> b"hello"
    #   3. binaire: groupes de 8 bits, "01101000 01101001" -> b"hi"
    # Pour déchiffrer, il suffit d'entrer le chiffré en hexa avec la même
    # clé et le même IV : Trivium est symétrique.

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

                # 2 chiffres hexadécimaux = 1 octet.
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

                # Conversion de la chaîne de bits en octets (le premier
                # bit saisi est le bit de poids fort du premier octet).
                data = int(value, 2).to_bytes(
                    len(value) // 8,
                    "big"
                )

            else:

                print("Choisis 1, 2 ou 3.")
                continue

            # Mêmes limites que le FPGA : le Wrapper refuse une longueur
            # nulle, et la longueur est codée sur 16 bits (max 65535).
            if not data:

                raise ValueError("Le message ne peut pas être vide.")

            if len(data) > 65535:

                raise ValueError(
                    "La taille maximale est de 65535 octets."
                )

            return data

        except (ValueError, UnicodeError) as exc:

            # Saisie incorrecte : on affiche l'erreur et on redemande.
            print(f"Entrée invalide : {exc}")


def read_key_or_iv(label):
    # Demande la clé ou l'IV : 10 octets = 20 caractères hexadécimaux.
    # Si l'utilisateur appuie seulement sur Entrée, une valeur aléatoire est
    # générée avec le module secrets (générateur adapté à la cryptographie).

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

                # Caractère non hexadécimal : on tombe sur le message
                # d'erreur ci-dessous.
                pass

        print(
            "  Valeur incorrecte : "
            "il faut exactement 20 caractères hexadécimaux."
        )


def read_exact(ser, size, timeout_s):
    # Lit exactement "size" octets sur le port série, ou s'arrête au bout de
    # timeout_s secondes. Renvoie ce qui a été reçu (éventuellement moins
    # que size, ce que l'appelant considère comme une erreur).
    # La boucle est nécessaire car ser.read() rend la main après le délai
    # du port (0,25 s) même si tous les octets ne sont pas encore arrivés :
    # le FPGA renvoie les octets chiffrés au fil de l'eau.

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
    # Envoie une trame au FPGA et récupère le message chiffré.
    # Renvoie (chiffré, durée de l'échange en ms).

    # Vérifications avant envoi (les mêmes règles que côté FPGA).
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

    # Construction de la trame, dans l'ordre attendu par le Wrapper :
    #   A5 | MODE | KEY (10 octets) | IV (10 octets) | LEN (2 octets) | DATA
    # La longueur est codée sur 2 octets, poids fort en premier ("big"),
    # comme le lisent les états S_LEN_H puis S_LEN_L du Wrapper.
    # La clé et l'IV sont envoyés tels quels : leur premier octet est le
    # premier octet affiché en hexa (convention des vecteurs eSTREAM).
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

    # On vide les octets éventuellement reçus avant (restes d'un échange
    # précédent) pour ne lire que la réponse à cette trame.
    ser.reset_input_buffer()

    # Envoi de toute la trame, puis attente que tout soit parti.
    ser.write(frame)

    ser.flush()

    # Délai d'attente de la réponse : au moins 3 s, ou le temps de transfert
    # du message à l'aller et au retour (10 bits par octet sur la ligne,
    # x2 pour aller + retour) plus 2 s de marge.
    timeout_s = max(
        3.0,
        (len(message) * 10 * 2 / BAUD_RATE) + 2.0
    )

    # La mesure commence après l'envoi : elle couvre surtout le retour des
    # octets chiffrés par l'UART, le temps de calcul du FPGA étant
    # négligeable (quelques microsecondes).
    started = time.perf_counter()

    # Le FPGA renvoie exactement autant d'octets que le message.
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
    # Essaie d'afficher des octets comme du texte. Un chiffré n'est en
    # général pas du texte valide : on affiche alors un message à la place.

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
    # Affiche le résultat de l'échange.

    # Keystream recalculé côté PC : comme C = P XOR Z, on a Z = P XOR C.
    keystream = bytes(
        a ^ b
        for a, b in zip(plaintext, ciphertext)
    )

    # Durée théorique du warmup : 1152 / F cycles, à 100 MHz
    # (1 cycle = 10 ns, donc cycles / 100 = durée en microsecondes).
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
    # Programme principal : ouvre le port série, puis enchaîne les
    # transactions (saisie -> envoi -> résultat) jusqu'à ce que
    # l'utilisateur arrête.

    global BAUD_RATE

    # Arguments de la ligne de commande :
    #   port   : port série de la carte (COM6 par défaut sous Windows,
    #            /dev/ttyUSB1 par exemple sous Linux)
    #   --baud : débit, 115200 par défaut (doit correspondre au FPGA)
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

        # Ouverture du port : 8 bits, sans parité, 1 bit de stop (8N1, réglage
        # par défaut de pyserial). timeout=0.25 : une lecture rend la main
        # après 0,25 s au plus ; write_timeout=3 : un envoi bloqué plus de 3 s
        # lève une erreur. Le "with" referme le port à la fin.
        with serial.Serial(
            args.port,
            BAUD_RATE,
            timeout=0.25,
            write_timeout=3
        ) as ser:

            # Petite pause après l'ouverture, puis vidage des tampons pour
            # partir d'une ligne propre.
            time.sleep(0.15)

            ser.reset_input_buffer()
            ser.reset_output_buffer()

            print("\nConnexion série établie.")

            # Boucle des transactions.
            while True:

                banner()

                # 1. Saisie des paramètres.
                factor = choose_factor()

                plaintext = read_message()

                print("\n[ PARAMÈTRES CRYPTOGRAPHIQUES ]")

                key = read_key_or_iv("Clé secrète K")

                iv = read_key_or_iv("Vecteur IV")

                # 2. Récapitulatif et confirmation.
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

                # 3. Envoi au FPGA, réception et affichage.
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

                    # Conseil prudent. Le FPGA abandonne de lui-même une trame
                    # incomplète après 1 s de silence (timeout du Wrapper),
                    # mais un reset (bouton central) efface aussi les LED
                    # d'erreur.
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

        # Port introuvable ou déjà utilisé par un autre programme.
        print(
            f"\nImpossible d'ouvrir {args.port} : {exc}"
        )

        return 2

    except KeyboardInterrupt:

        # Ctrl+C.
        print("\nArrêt demandé par l'utilisateur.")

        return 130

    print("\nFin du démonstrateur. À bientôt !")

    return 0


if __name__ == "__main__":

    raise SystemExit(main())
