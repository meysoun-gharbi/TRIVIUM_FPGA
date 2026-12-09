-- =============================================================================
-- Trivium_uart_wrapper.vhd : module de plus haut niveau (top) du projet
-- =============================================================================
--
-- ROLE
--   Ce module relie le monde exterieur (PC + liaison serie) au coeur Trivium.
--   Il contient :
--     - u_rx   : le recepteur UART (octets venant du PC) ;
--     - u_tx   : l'emetteur UART (octets chiffres renvoyes au PC) ;
--     - u_core : le coeur Trivium (Trivium_Dynamic_Core) ;
--     - une machine a etats qui decode la trame envoyee par le PC et
--       distribue chaque octet au bon endroit du coeur ;
--     - la detection d'erreurs et les 4 LED d'etat.
--
-- FORMAT DE LA TRAME ENVOYEE PAR LE PC (Host_demo.py)
--
--   A5 | MODE | KEY (10 octets) | IV (10 octets) | LEN_H | LEN_L | DATA (N octets)
--
--   A5         : octet de synchronisation (debut de trame)
--   MODE       : facteur de parallelisation (01, 08, 10, 20 ou 40 en hexa
--                = x1, x8, x16, x32, x64 rounds par cycle)
--   KEY, IV    : cle et vecteur d'initialisation de 80 bits chacun
--   LEN_H/L    : longueur N du message sur 16 bits, poids fort en premier
--   DATA       : message en clair
--   Le FPGA renvoie N octets chiffres, sans en-tete.
--
-- PARCOURS D'UN OCTET DANS LE FPGA
--
--   uart_rx_pin --> u_rx --(rx_d, rx_v)--> registre rx_byte/rx_pending
--       --> machine a etats (selon l'etat, l'octet devient :
--             MODE  -> factor_byte           -> factor_in du coeur
--             KEY/IV-> cfg_data/cfg_valid     -> interface cfg du coeur
--             LEN   -> len_h / remaining      (reste dans le Wrapper)
--             DATA  -> din_data/din_valid     -> interface din du coeur)
--       coeur --(dout_data, dout_valid)--> u_tx --> uart_tx_pin
--
--   Les octets chiffres ne repassent PAS par la machine a etats : la sortie
--   du coeur est reliee directement a l'emetteur UART.
--
-- POIGNEE DE MAIN valid / ready (utilisee entre tous les blocs)
--   Le producteur met la donnee et valid = '1', puis les maintient.
--   Le consommateur met ready = '1' quand il peut la prendre.
--   La donnee est transferee au front d'horloge ou valid = '1' ET ready = '1'.
--   C'est ce mecanisme qui permet d'absorber les pauses : si le coeur est
--   occupe (initialisation, attente de l'emetteur...), le Wrapper garde son
--   octet et attend.
--
-- LED
--   led(0) : systeme pret, en attente d'une trame (etat S_SYNC)
--   led(1) : trame en cours de reception
--   led(2) : erreur de reception (memorisee jusqu'au reset)
--   led(3) : timeout (memorise jusqu'au reset)
-- =============================================================================

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity Trivium_UART_Wrapper is

    generic (
        CLK_FREQ_HZ    : integer := 100_000_000;  -- frequence de l'horloge de la carte (Hz)
        BAUD           : integer := 115_200;      -- debit de la liaison serie (bits/s)
        TIMEOUT_CYCLES : integer := 100_000_000;  -- delai max entre 2 octets d'une trame
                                                  -- (100 000 000 cycles = 1 s a 100 MHz)
        ESTREAM_CONV   : boolean := true          -- convention d'ordre des bits du coeur
                                                  -- (true = convention des vecteurs eSTREAM)
    );

    port (
        clk         : in  std_logic;                     -- horloge 100 MHz (broche W5)
        rst         : in  std_logic;                     -- bouton central btnC (U18), actif a '1'
        uart_rx_pin : in  std_logic;                     -- ligne serie PC -> FPGA (B18)
        uart_tx_pin : out std_logic;                     -- ligne serie FPGA -> PC (A18)
        led         : out std_logic_vector(3 downto 0)   -- LED LD0 a LD3
    );

end entity Trivium_UART_Wrapper;

architecture RTL of Trivium_UART_Wrapper is

    -- Duree d'un bit UART en cycles d'horloge : 100 000 000 / 115 200 = 868.
    -- Cette constante est transmise au recepteur et a l'emetteur.
    constant CLKS_PER_BIT : integer := CLK_FREQ_HZ / BAUD;

    -- Octet qui marque le debut d'une trame.
    constant SYNC_BYTE : std_logic_vector(7 downto 0) := x"A5";

    -- Etats de la machine de decodage de trame. Chaque etat correspond au
    -- champ de la trame que l'on attend :
    --   S_SYNC  : attente de l'octet A5
    --   S_MODE  : lecture du facteur de parallelisation
    --   S_CFG   : transfert des 20 octets de configuration (cle puis IV)
    --   S_LEN_H : lecture de l'octet de poids fort de la longueur
    --   S_LEN_L : lecture de l'octet de poids faible de la longueur
    --   S_DATA  : transfert des N octets du message vers le coeur
    type state_t is (
        S_SYNC,
        S_MODE,
        S_CFG,
        S_LEN_H,
        S_LEN_L,
        S_DATA
    );

    signal state : state_t := S_SYNC;

    -- Reset resynchronise. Le bouton est asynchrone par rapport a l'horloge :
    -- on le fait passer par deux bascules (rst_meta puis rst_s). rst_s est le
    -- reset utilise par tous les blocs. Valeur initiale '1' : le systeme
    -- demarre en reset jusqu'aux premiers fronts d'horloge.
    signal rst_meta : std_logic := '1';
    signal rst_s : std_logic := '1';

    -- Sorties du recepteur UART :
    --   rx_d  : octet recu
    --   rx_v  : impulsion de 1 cycle "nouvel octet disponible dans rx_d"
    --   rx_fe : impulsion de 1 cycle "erreur de trame UART" (stop invalide)
    signal rx_d : std_logic_vector(7 downto 0);
    signal rx_v : std_logic;
    signal rx_fe : std_logic;

    -- Sortie ready de l'emetteur UART ('1' = emetteur libre).
    signal tx_ready : std_logic;

    -- Registre de reception d'un octet (tampon d'un octet).
    -- Le recepteur ne presente un octet que pendant 1 cycle ; on le recopie
    -- donc dans rx_byte et on leve rx_pending = '1' ("un octet attend d'etre
    -- traite"). La machine a etats le consomme quand elle peut, ce qui remet
    -- rx_pending a '0'. Elle a pour cela toute la duree de l'octet suivant
    -- (environ 86,8 us).
    signal rx_pending : std_logic := '0';
    signal rx_byte : std_logic_vector(7 downto 0) := (others => '0');

    -- Impulsion de 1 cycle envoyee au coeur pour le remettre a zero quand une
    -- trame est abandonnee (erreur, timeout, longueur nulle).
    signal core_restart : std_logic := '0';

    -- Code du facteur de parallelisation recu dans le champ MODE.
    -- Relie a factor_in du coeur. Valeur par defaut 08 (x8).
    signal factor_byte : std_logic_vector(7 downto 0) := x"08";

    -- Interface de configuration vers le coeur (cle et IV, un octet a la fois).
    --   cfg_valid : '1' = un octet de configuration est presente au coeur
    --   cfg_ready : '1' = le coeur peut l'accepter (sortie du coeur)
    --   cfg_data  : l'octet presente
    signal cfg_valid : std_logic := '0';
    signal cfg_ready : std_logic;
    signal cfg_data : std_logic_vector(7 downto 0) := (others => '0');

    -- Interface des donnees en clair vers le coeur.
    --   din_valid : '1' = un octet clair est presente au coeur
    --   din_ready : '1' = le coeur peut le chiffrer (sortie du coeur)
    --   din_last  : '1' = cet octet est le dernier du message
    --   din_data  : l'octet clair
    signal din_valid : std_logic := '0';
    signal din_ready : std_logic;
    signal din_last : std_logic := '0';
    signal din_data : std_logic_vector(7 downto 0) := (others => '0');

    -- Interface des donnees chiffrees, du coeur vers l'emetteur UART.
    --   dout_valid : '1' = un octet chiffre est disponible
    --   dout_ready : '1' = l'emetteur peut le prendre (= tx_ready)
    --   dout_data  : l'octet chiffre
    --   dout_last  : '1' = dernier octet chiffre du message (non utilise ici)
    signal dout_valid : std_logic;
    signal dout_ready : std_logic;
    signal dout_data : std_logic_vector(7 downto 0);
    signal dout_last : std_logic;

    -- Numero de l'octet de configuration en cours (0 a 9 = cle, 10 a 19 = IV).
    signal cfg_cnt : integer range 0 to 19 := 0;

    -- Octet de poids fort de la longueur, garde en attendant le poids faible.
    signal len_h : std_logic_vector(7 downto 0) := (others => '0');

    -- Nombre d'octets du message qu'il reste a transmettre au coeur.
    -- Initialise a N, decremente a chaque octet accepte par le coeur.
    signal remaining : unsigned(15 downto 0) := (others => '0');

    -- Compteur de cycles sans reception d'octet pendant une trame.
    -- S'il atteint TIMEOUT_CYCLES-1 (1 s), la trame est abandonnee : cela
    -- evite que le systeme reste bloque si le PC s'arrete au milieu d'une
    -- trame.
    signal timeout_cnt : integer range 0 to TIMEOUT_CYCLES-1 := 0;

    -- Indicateurs d'erreur, affiches sur les LED. Ils restent a '1' jusqu'au
    -- prochain reset (bouton btnC), pour que l'erreur reste visible.
    --   err_rx : erreur de reception (mode invalide, erreur de trame UART,
    --            octet perdu par debordement)
    --   err_to : timeout
    signal err_rx : std_logic := '0';
    signal err_to : std_logic := '0';

begin

    -- -------------------------------------------------------------------------
    -- Synchronisation du reset : rst -> rst_meta -> rst_s
    -- -------------------------------------------------------------------------
    process(clk)
    begin

        if rising_edge(clk) then

            rst_meta <= rst;
            rst_s <= rst_meta;

        end if;

    end process;

    -- -------------------------------------------------------------------------
    -- Recepteur UART : transforme la ligne serie du PC en octets (rx_d, rx_v).
    -- -------------------------------------------------------------------------
    u_rx : entity work.uart_rx

        generic map (
            CLKS_PER_BIT => CLKS_PER_BIT
        )

        port map (
            clk => clk,
            rst => rst_s,
            rx => uart_rx_pin,
            data => rx_d,
            valid => rx_v,
            frame_error => rx_fe
        );

    -- -------------------------------------------------------------------------
    -- Emetteur UART : envoie au PC les octets chiffres produits par le coeur.
    -- Son entree est branchee directement sur la sortie dout du coeur.
    -- -------------------------------------------------------------------------
    u_tx : entity work.uart_tx

        generic map (
            CLKS_PER_BIT => CLKS_PER_BIT
        )

        port map (
            clk => clk,
            rst => rst_s,
            valid => dout_valid,
            ready => tx_ready,
            data => dout_data,
            tx => uart_tx_pin
        );

    -- Le coeur ne peut sortir un nouvel octet chiffre que si l'emetteur est
    -- libre.
    dout_ready <= tx_ready;

    -- -------------------------------------------------------------------------
    -- Coeur Trivium : recoit le facteur, la cle, l'IV puis le message, et
    -- produit le message chiffre.
    -- -------------------------------------------------------------------------
    u_core : entity work.Trivium_Dynamic_Core

        generic map (
            ESTREAM_CONV => ESTREAM_CONV
        )

        port map (
            clk => clk,
            rst => rst_s,
            restart => core_restart,

            factor_in => factor_byte,

            cfg_valid => cfg_valid,
            cfg_ready => cfg_ready,
            cfg_data => cfg_data,

            din_valid => din_valid,
            din_ready => din_ready,
            din_data => din_data,
            din_last => din_last,

            dout_valid => dout_valid,
            dout_ready => dout_ready,
            dout_data => dout_data,
            dout_last => dout_last
        );

    -- -------------------------------------------------------------------------
    -- LED d'etat
    -- -------------------------------------------------------------------------
    led(0) <= '1' when state = S_SYNC else '0';   -- pret, attente de trame
    led(1) <= '1' when state /= S_SYNC else '0';  -- trame en cours
    led(2) <= err_rx;                             -- erreur de reception
    led(3) <= err_to;                             -- timeout

    -- -------------------------------------------------------------------------
    -- Processus principal : decodage de la trame, gestion du tampon de
    -- reception, detection d'erreurs et timeout.
    -- -------------------------------------------------------------------------
    main : process(clk)

        -- Variables locales, recalculees a chaque cycle (elles prennent
        -- effet immediatement, contrairement aux signaux) :
        --   take        : '1' si la machine a etats consomme l'octet en
        --                 attente (rx_byte) pendant ce cycle
        --   abort_frame : '1' si la trame en cours doit etre abandonnee
        --                 pendant ce cycle
        variable take : std_logic;
        variable abort_frame : std_logic;

    begin

        if rising_edge(clk) then

            -- Valeurs par defaut a chaque cycle.
            take := '0';
            abort_frame := '0';

            -- core_restart est une impulsion : '0' sauf au cycle ou une trame
            -- est abandonnee (voir la fin du processus).
            core_restart <= '0';

            if rst_s = '1' then

                -- Reset : tout revient a l'etat initial, erreurs effacees.

                state <= S_SYNC;

                rx_pending <= '0';
                rx_byte <= (others => '0');

                factor_byte <= x"08";

                cfg_valid <= '0';
                cfg_data <= (others => '0');

                din_valid <= '0';
                din_last <= '0';
                din_data <= (others => '0');

                cfg_cnt <= 0;

                len_h <= (others => '0');
                remaining <= (others => '0');

                timeout_cnt <= 0;

                err_rx <= '0';
                err_to <= '0';

                core_restart <= '0';

            else

                -- =============================================================
                -- 1) MACHINE A ETATS DE TRAME
                --    Dans chaque etat, on regarde si un octet attend
                --    (rx_pending = '1') et on decide quoi en faire.
                -- =============================================================
                case state is

                    -- ---------------------------------------------------------
                    -- Attente du debut de trame. Tout octet est consomme ;
                    -- seul A5 fait avancer. Les autres octets (parasites,
                    -- restes d'une trame precedente) sont ignores sans erreur.
                    -- ---------------------------------------------------------
                    when S_SYNC =>

                        if rx_pending = '1' then

                            take := '1';

                            if rx_byte = SYNC_BYTE then
                                state <= S_MODE;
                            end if;

                        end if;

                    -- ---------------------------------------------------------
                    -- Lecture du facteur de parallelisation. Seuls 5 codes
                    -- sont acceptes. Le code est memorise dans factor_byte ;
                    -- le coeur le lira a la reception du 1er octet de cle.
                    -- Un code inconnu leve err_rx et abandonne la trame.
                    -- ---------------------------------------------------------
                    when S_MODE =>

                        if rx_pending = '1' then

                            take := '1';

                            if rx_byte = x"01" or
                               rx_byte = x"08" or
                               rx_byte = x"10" or
                               rx_byte = x"20" or
                               rx_byte = x"40" then

                                factor_byte <= rx_byte;
                                cfg_cnt <= 0;
                                state <= S_CFG;

                            else

                                err_rx <= '1';
                                abort_frame := '1';

                            end if;

                        end if;

                    -- ---------------------------------------------------------
                    -- Transfert de la cle (10 octets) puis de l'IV (10 octets)
                    -- vers le coeur, un octet a la fois. Pour chaque octet :
                    --   a) cfg_valid = '0' et un octet attend : on le place
                    --      sur cfg_data et on met cfg_valid = '1' ;
                    --   b) cfg_valid = '1' : on attend que le coeur l'accepte
                    --      (cfg_ready = '1'), puis on retombe cfg_valid et on
                    --      passe a l'octet suivant.
                    -- Le coeur range chaque octet dans son etat interne des
                    -- qu'il le recoit : la cle et l'IV peuvent donc arriver
                    -- progressivement, avec des pauses entre les octets.
                    -- Apres le 20e octet (cfg_cnt = 19), le coeur demarre seul
                    -- son initialisation et on passe a la lecture de la
                    -- longueur.
                    -- ---------------------------------------------------------
                    when S_CFG =>

                        if cfg_valid = '1' then

                            if cfg_ready = '1' then

                                -- Octet accepte par le coeur a ce front.
                                cfg_valid <= '0';

                                if cfg_cnt = 19 then
                                    state <= S_LEN_H;
                                else
                                    cfg_cnt <= cfg_cnt + 1;
                                end if;

                            end if;

                        elsif rx_pending = '1' then

                            take := '1';
                            cfg_data <= rx_byte;
                            cfg_valid <= '1';

                        end if;

                    -- ---------------------------------------------------------
                    -- Octet de poids fort de la longueur : on le garde.
                    -- (Pendant ce temps, le coeur fait son initialisation.)
                    -- ---------------------------------------------------------
                    when S_LEN_H =>

                        if rx_pending = '1' then

                            take := '1';
                            len_h <= rx_byte;
                            state <= S_LEN_L;

                        end if;

                    -- ---------------------------------------------------------
                    -- Octet de poids faible : on reconstitue N = len_h & octet
                    -- (concatenation = N sur 16 bits). N = 0 n'a pas de sens :
                    -- la trame est abandonnee. Sinon remaining = N.
                    -- ---------------------------------------------------------
                    when S_LEN_L =>

                        if rx_pending = '1' then

                            take := '1';

                            if (len_h & rx_byte) = x"0000" then

                                abort_frame := '1';

                            else

                                remaining <= unsigned(len_h & rx_byte);
                                state <= S_DATA;

                            end if;

                        end if;

                    -- ---------------------------------------------------------
                    -- Transfert des octets du message vers le coeur, avec la
                    -- meme poignee de main que pour la configuration :
                    --   a) din_valid = '0' et un octet attend : on le presente
                    --      au coeur. Si c'est le dernier (remaining = 1), on
                    --      leve aussi din_last ;
                    --   b) din_valid = '1' : on attend din_ready = '1', puis
                    --      on decremente remaining.
                    -- Si le coeur est occupe (initialisation pas finie,
                    -- emetteur UART pas encore libre...), l'octet attend ici.
                    -- Apres le dernier octet, retour en S_SYNC : une nouvelle
                    -- trame peut commencer pendant que l'emetteur renvoie
                    -- encore les derniers octets chiffres.
                    -- ---------------------------------------------------------
                    when S_DATA =>

                        if din_valid = '1' then

                            if din_ready = '1' then

                                -- Octet accepte (et chiffre) par le coeur.
                                din_valid <= '0';
                                din_last <= '0';

                                remaining <= remaining - 1;

                                if remaining = 1 then
                                    -- C'etait le dernier octet du message.
                                    state <= S_SYNC;
                                end if;

                            end if;

                        elsif rx_pending = '1' then

                            take := '1';

                            din_data <= rx_byte;
                            din_valid <= '1';

                            if remaining = 1 then
                                din_last <= '1';
                            else
                                din_last <= '0';
                            end if;

                        end if;

                end case;

                -- =============================================================
                -- 2) TAMPON DE RECEPTION D'UN OCTET
                -- =============================================================

                -- One-byte RX holding register.

                -- Si la machine a etats a consomme l'octet, la place se libere.
                if take = '1' then
                    rx_pending <= '0';
                end if;

                -- Un nouvel octet arrive du recepteur UART.
                if rx_v = '1' then

                    if rx_pending = '1' and take = '0' then

                        -- Debordement : l'octet precedent n'a pas encore ete
                        -- traite et le nouveau ecraserait le premier. Un octet
                        -- serait perdu : on signale l'erreur et on abandonne
                        -- la trame.
                        err_rx <= '1';
                        abort_frame := '1';

                    else

                        -- Place libre (ou liberee ce cycle) : on range l'octet.
                        rx_byte <= rx_d;
                        rx_pending <= '1';

                    end if;

                end if;

                -- Erreur de trame UART (bit de stop invalide) : l'octet est
                -- faux, la trame est abandonnee.
                if rx_fe = '1' then

                    err_rx <= '1';
                    abort_frame := '1';

                end if;

                -- =============================================================
                -- 3) TIMEOUT DE TRAME
                --    Le compteur ne tourne que pendant une trame (pas en
                --    S_SYNC) et repart de 0 a chaque octet recu. Il mesure donc
                --    la pause depuis le dernier octet. Une pause de plus de
                --    TIMEOUT_CYCLES cycles (1 s) abandonne la trame.
                -- =============================================================

                -- Frame timeout.

                if state = S_SYNC then

                    timeout_cnt <= 0;

                elsif rx_v = '1' then

                    timeout_cnt <= 0;

                elsif timeout_cnt = TIMEOUT_CYCLES-1 then

                    err_to <= '1';
                    abort_frame := '1';

                else

                    timeout_cnt <= timeout_cnt + 1;

                end if;

                -- =============================================================
                -- 4) ABANDON DE TRAME
                --    Commun a toutes les erreurs : retour en attente de A5,
                --    effacement des transferts en cours, et impulsion
                --    core_restart pour remettre le coeur a zero (il oublie la
                --    cle, l'IV et le keystream). La trame suivante repart
                --    proprement. Ce bloc est place en dernier : ses
                --    affectations l'emportent sur celles faites plus haut
                --    pendant le meme cycle.
                -- =============================================================
                if abort_frame = '1' then

                    state <= S_SYNC;

                    rx_pending <= '0';

                    cfg_valid <= '0';

                    din_valid <= '0';
                    din_last <= '0';

                    cfg_cnt <= 0;

                    remaining <= (others => '0');

                    timeout_cnt <= 0;

                    core_restart <= '1';

                end if;

            end if;

        end if;

    end process;

end architecture RTL;
