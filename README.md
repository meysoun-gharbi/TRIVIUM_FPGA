# Trivium sur FPGA (Basys 3)

Implémentation matérielle du chiffrement par flot **Trivium** en VHDL sur une carte **Digilent Basys 3** (Xilinx Artix-7), pilotée depuis un PC par une liaison série UART.

L'objectif est un Trivium **utilisable**, et pas seulement fonctionnel :

- la clé et l'IV arrivent **progressivement, octet par octet** ;
- le flux de données peut comporter des **pauses** ;
- le **facteur de parallélisation** (×1, ×8, ×16, ×32 ou ×64 rounds par cycle) se choisit **à l'exécution**, sans régénérer le bitstream.

Le PC envoie le facteur, la clé, l'IV et un message ; le FPGA renvoie le message chiffré.

---

## Contenu du dépôt

```
TRIVIUM_FPGA/
├── TRIVIUM_FPGA.xpr                     Projet Vivado 2022.2
├── Host_demo.py                         Script PC de test (Python)
└── TRIVIUM_FPGA.srcs/
    ├── constrs_1/new/
    │   └── Basys3.xdc                   Contraintes (broches, horloge)
    ├── sources_1/new/
    │   ├── Trivium_uart_wrapper.vhd     Module de plus haut niveau (top)
    │   ├── Trivium_Dynamic_Core.vhd     Cœur Trivium à facteur dynamique
    │   ├── Uart_rx.vhd                  Récepteur UART
    │   ├── Uart_tx.vhd                  Émetteur UART
    │   ├── Trivium_core.vhd             Ancienne version : cœur à facteur fixe
    │   ├── Trivium_Sequentiel_Adapter.vhd  Ancienne version : adaptateur bit à bit
    │   └── key_Sequence_Module.vhd      Ancienne version : générateur série
    └── sim_1/new/
        ├── tb_Trivium_Core.vhd             Test du cœur à facteur fixe
        ├── tb_Trivium_Dynamic_Core.vhd     Test du cœur implanté + latence
        ├── tb_Trivium_UART_wrapper.vhd     Test du système complet par l'UART
        ├── tb_Dynamic_Core_throughput.vhd  Mesure du débit du cœur
        └── tb_Wrapper_long_stream.vhd      Flux UART continu de longue durée
```

Tous les fichiers sources sont commentés : chaque fichier commence par un en-tête qui explique son rôle et le chemin des données.

### Sources de conception

| Fichier | Implanté sur la carte | Rôle |
|---|---|---|
| `Trivium_uart_wrapper.vhd` | oui (top) | Décode la trame reçue du PC, alimente le cœur, gère les erreurs et les LED. |
| `Trivium_Dynamic_Core.vhd` | oui | Cœur Trivium. Le facteur de parallélisation est choisi à l'exécution. |
| `Uart_rx.vhd` | oui | Récepteur UART 8N1 (115200 bauds). |
| `Uart_tx.vhd` | oui | Émetteur UART 8N1 avec poignée de main `valid`/`ready`. |
| `Trivium_core.vhd` | non | Cœur à facteur **fixe** (generic `UNROLL_FACTOR`), version précédente du cœur dynamique. Utilisé par `tb_Trivium_Core.vhd`. |
| `Trivium_Sequentiel_Adapter.vhd` | non | Première version : adapte le générateur série à l'interface octet. |
| `key_Sequence_Module.vhd` | non | Première version : générateur Trivium série (un bit par cycle). |

### Bancs de test

| Fichier | Generic | Rôle |
|---|---|---|
| `tb_Trivium_Core.vhd` | — | Cœur à facteur fixe : vecteurs eSTREAM, rechargement d'une nouvelle clé, `restart` au milieu d'un message. `valid` et `ready` sont pilotés de façon pseudo-aléatoire pour simuler des pauses. |
| `tb_Trivium_Dynamic_Core.vhd` | `FACTOR` (1, 8, 16, 32, 64) | Cœur implanté : mêmes scénarios, plus un message de 100 octets comparé octet par octet. Affiche aussi la latence d'initialisation. |
| `tb_Trivium_UART_wrapper.vhd` | `MODE_BYTE` (1, 8, 16, 32, 64), `CPB` | Système complet : le banc envoie les trames bit à bit sur la ligne série et relit la sortie. Trames enchaînées, octets parasites, timeout, longueur nulle, code MODE invalide. |
| `tb_Dynamic_Core_throughput.vhd` | `FACTOR` | Mesure du nombre de cycles par octet chiffré. |
| `tb_Wrapper_long_stream.vhd` | `N`, `BIT_PS` | Envoie un long message en continu sur l'UART et signale un éventuel débordement. |

Les trois premiers bancs sont auto-vérifiants : ils affichent `... OK` pour chaque scénario puis `TEST PASSED`, ou s'arrêtent sur un message d'erreur. Les deux derniers affichent une mesure.

---

## Architecture

```
 PC (Host_demo.py)
      │  USB-UART, 115200 bauds, 8N1
      ▼
 ┌──────────────── Trivium_UART_Wrapper (FPGA) ────────────────┐
 │                                                             │
 │  Uart_rx ──► machine à états de trame ──► Trivium_Dynamic_Core
 │                (S_SYNC … S_DATA)          (LOAD / WARMUP /  │
 │                                             RUN / FINISH)   │
 │  Uart_tx ◄────────────── octets chiffrés ◄──────┘           │
 └─────────────────────────────────────────────────────────────┘
      │
      ▼
 PC : N octets chiffrés
```

Tous les échanges entre blocs utilisent une poignée de main `valid`/`ready` : un octet est transféré au front d'horloge où les deux signaux valent 1. Un bloc occupé (cœur en initialisation, émetteur en cours d'envoi) fait donc simplement attendre son voisin, sans perte de données.

### Protocole PC → FPGA

```
A5 | MODE | KEY (10 octets) | IV (10 octets) | LEN_H | LEN_L | DATA (N octets)
```

| Champ | Taille | Description |
|---|---|---|
| `A5` | 1 octet | Début de trame. Les autres octets reçus en attente sont ignorés. |
| `MODE` | 1 octet | Facteur : `01` (×1), `08` (×8), `10` (×16), `20` (×32), `40` (×64). Tout autre code rejette la trame. |
| `KEY` | 10 octets | Clé de 80 bits. |
| `IV` | 10 octets | Vecteur d'initialisation de 80 bits. |
| `LEN_H`, `LEN_L` | 2 octets | Longueur N du message, poids fort en premier (1 à 65535). |
| `DATA` | N octets | Message en clair. |

Le FPGA renvoie **N octets chiffrés**, sans en-tête. Le chiffrement par flot étant symétrique, renvoyer le chiffré avec la même clé et le même IV redonne le clair.

### Gestion des erreurs

Le Wrapper abandonne la trame et réinitialise le cœur en cas de code MODE invalide, d'erreur de trame UART, d'octet perdu, de longueur nulle, ou de plus d'**1 s** sans octet au milieu d'une trame (timeout).

| LED | Signification |
|---|---|
| LD0 | Prêt, en attente d'une trame |
| LD1 | Trame en cours de réception |
| LD2 | Erreur de réception (reste allumée jusqu'au reset) |
| LD3 | Timeout (reste allumée jusqu'au reset) |

---

## Matériel et logiciels

| Élément | Version | Rôle |
|---|---|---|
| Carte Digilent Basys 3 | FPGA `xc7a35tcpg236-1` | Implémentation de Trivium |
| Câble USB | — | Programmation de la carte et liaison UART |
| AMD/Xilinx Vivado | 2022.2 | Synthèse, simulation, bitstream, programmation |
| Python | 3.6 ou ultérieure | Script `Host_demo.py` |
| PySerial | 3.x | Accès au port série (seule bibliothèque à installer) |

Installation de PySerial :

```
py -m pip install pyserial
```

### Broches utilisées (`Basys3.xdc`)

| Port | Broche | Élément de la carte |
|---|---|---|
| `clk` | W5 | Horloge 100 MHz |
| `rst` | U18 | Bouton central `btnC` |
| `uart_rx_pin` | B18 | RsRx (PC → FPGA) |
| `uart_tx_pin` | A18 | RsTx (FPGA → PC) |
| `led[0..3]` | U16, E19, U19, V19 | LED LD0 à LD3 |

---

## Utilisation

### 1. Programmer la carte

1. Cloner le dépôt :
   ```
   git clone https://github.com/meysoun-gharbi/TRIVIUM_FPGA.git
   ```
2. Ouvrir `TRIVIUM_FPGA.xpr` dans Vivado 2022.2. Le top est déjà réglé sur `Trivium_UART_Wrapper`.
3. **Generate Bitstream** (lance la synthèse et l'implémentation).
4. Brancher la Basys 3 en USB et l'allumer.
5. **Open Hardware Manager → Open Target → Auto Connect**, puis **Program Device**.
6. Appuyer une fois sur `btnC` : seule LD0 doit être allumée.

### 2. Simuler (optionnel)

1. Dans **Simulation Sources**, choisir un banc avec **Set as Top**. Si un banc n'apparaît pas dans la liste, l'ajouter avec **Add Sources → Add or create simulation sources**.
2. Pour choisir le facteur ou le mode : **Settings → Simulation → Elaboration**, option `xsim.elaborate.xelab.more_options`, par exemple :
   ```
   -generic_top "FACTOR=64"
   -generic_top "MODE_BYTE=1"
   ```
3. **Run Behavioral Simulation**, puis taper `run all` dans la console Tcl (la durée par défaut de 1000 ns ne suffit pas). Le résultat s'affiche dans la console.

### 3. Lancer le script de test

Le numéro du port série se trouve dans le Gestionnaire de périphériques Windows, rubrique *Ports (COM et LPT)*.

```
py Host_demo.py COM6                 # port série (COM6 par défaut)
py Host_demo.py COM6 --baud 115200   # débit (115200 par défaut)
```

Le script est interactif. Pour chaque transaction, il demande :

1. le facteur de parallélisation ;
2. le message, en texte, en hexadécimal ou en binaire ;
3. la clé et l'IV en hexadécimal (20 caractères), ou les génère au hasard si on appuie sur Entrée.

Il affiche ensuite le clair, le chiffré, le keystream recalculé (`Z = clair XOR chiffré`) et la durée de l'échange.

### 4. Vérification rapide

Avec le vecteur de test officiel eSTREAM, quel que soit le facteur choisi :

```
Message (hex) : 0000000000000000
Clé           : 80000000000000000000
IV            : 00000000000000000000
Chiffré attendu : 38eb86ff730d7a9c
```

---

## Résultats

Tous les bancs de test passent pour les cinq facteurs. Le système a aussi été validé sur la carte.

| Facteur | Latence d'initialisation | Débit du cœur |
|---|---|---|
| ×1 | 1161 cycles (11,6 µs) | 9 cycles/octet (11,1 Mo/s) |
| ×8 | 146 cycles (1,46 µs) | 2 cycles/octet (50 Mo/s) |
| ×16 | 74 cycles (0,74 µs) | 1,5 cycle/octet (66,7 Mo/s) |
| ×32 | 38 cycles (0,38 µs) | 1,25 cycle/octet (80 Mo/s) |
| ×64 | 20 cycles (0,20 µs) | 1,125 cycle/octet (88,9 Mo/s) |

Mesures en simulation, à 100 MHz. Vu du PC, c'est la liaison UART (environ 11,5 ko/s) qui limite le débit : le cœur le plus lent est environ 1000 fois plus rapide.

**Limite connue :** la liaison série n'a pas de contrôle de flux. Si le PC émet légèrement plus vite que la carte (+0,16 %), un message envoyé en continu déborde après environ 1800 octets (voir `tb_Wrapper_long_stream.vhd`). Les messages courts ne sont pas concernés.

---

## Auteur

Meysoun Gharbi — Master 2 Cybersécurité des Systèmes Embarqués, Université Bretagne Sud, 2026–2027.
