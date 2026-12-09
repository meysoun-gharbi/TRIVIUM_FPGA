-- =============================================================================
-- Uart_rx.vhd : recepteur UART 8N1 (8 bits de donnees, pas de parite, 1 stop)
-- =============================================================================
--
-- ROLE DANS LE SYSTEME
--   C'est la porte d'entree du FPGA. Le PC (script Host_demo.py) envoie la
--   trame octet par octet sur le fil RsRx (broche B18). Ce bloc transforme le
--   signal serie (un bit apres l'autre) en octets paralleles de 8 bits, qu'il
--   remet au Wrapper (Trivium_uart_wrapper.vhd).
--
-- FORMAT D'UN OCTET SUR LA LIGNE (au repos, la ligne vaut '1')
--
--      repos | start | b0 | b1 | b2 | b3 | b4 | b5 | b6 | b7 | stop | repos
--        1   |   0   |  bits de donnees, LSB (b0) en premier  |  1   |   1
--
--   Chaque bit dure CLKS_PER_BIT cycles d'horloge :
--   100 MHz / 115200 bauds = 868 cycles par bit (8,68 us).
--
-- PRINCIPE
--   1. On attend le front descendant qui marque le debut du bit de start.
--   2. On se place au MILIEU du bit de start (868/2 cycles) pour verifier que
--      ce n'est pas un parasite.
--   3. A partir de la, on attend une periode de bit complete (868 cycles)
--      entre chaque lecture : on lit donc chaque bit de donnees en son milieu,
--      la ou le signal est le plus stable.
--   4. On lit le bit de stop : s'il vaut '1', l'octet est correct et on le
--      publie ; sinon on signale une erreur de trame.
--
-- SORTIES
--   data        : dernier octet recu correctement.
--   valid       : impulsion de 1 cycle quand un nouvel octet est disponible
--                 dans data. Le recepteur n'attend personne : c'est au
--                 Wrapper de copier l'octet pendant ce cycle.
--   frame_error : impulsion de 1 cycle si le bit de stop etait a '0'
--                 (mauvais debit, ligne perturbee...).
-- =============================================================================

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity uart_rx is
    generic (
        -- Nombre de cycles d'horloge par bit. Le Wrapper le calcule et le
        -- transmet (CLK_FREQ_HZ / BAUD = 868). 868 est la valeur par defaut.
        CLKS_PER_BIT : integer := 868
    );
    port (
        clk         : in  std_logic;                     -- horloge 100 MHz
        rst         : in  std_logic;                     -- reset synchrone, actif a '1'
        rx          : in  std_logic;                     -- ligne serie venant du PC
        data        : out std_logic_vector(7 downto 0);  -- octet recu
        valid       : out std_logic;                     -- '1' pendant 1 cycle : octet dispo
        frame_error : out std_logic                      -- '1' pendant 1 cycle : stop invalide
    );
end entity;

architecture RTL of uart_rx is

    -- Etats de la machine de reception (un etat par partie de l'octet) :
    --   IDLE      : ligne au repos, on attend un bit de start
    --   START     : on verifie le bit de start en son milieu
    --   DATA_BITS : on lit les 8 bits de donnees
    --   STOP      : on lit le bit de stop et on publie l'octet
    type state_t is (IDLE, START, DATA_BITS, STOP);
    signal state : state_t := IDLE;

    -- Chaine de synchronisation de l'entree rx.
    -- rx vient de l'exterieur et change a n'importe quel moment par rapport a
    -- notre horloge : la lire directement risque la metastabilite (une
    -- bascule qui reste un moment entre 0 et 1). On la fait donc passer par
    -- deux bascules en serie (rx_meta puis rx_sync) ; seule rx_sync est
    -- utilisee par la logique.
    -- rx_prev garde la valeur de rx_sync au cycle precedent, pour detecter un
    -- front descendant (passage de 1 a 0 = debut du bit de start).
    -- Valeur initiale '1' = ligne au repos.
    signal rx_meta : std_logic := '1';
    signal rx_sync : std_logic := '1';
    signal rx_prev : std_logic := '1';

    -- clk_cnt : compte les cycles d'horloge a l'interieur d'un bit
    --           (de 0 a CLKS_PER_BIT-1), pour savoir quand lire la ligne.
    -- bit_idx : numero du bit de donnees en cours de lecture (0 a 7).
    signal clk_cnt : integer range 0 to CLKS_PER_BIT-1 := 0;
    signal bit_idx : integer range 0 to 7 := 0;

    -- shreg : registre ou l'on range les bits au fur et a mesure de leur
    --         reception (bit_idx indique la case a remplir).
    signal shreg : std_logic_vector(7 downto 0) :=
        (others => '0');

    -- data_reg : copie de l'octet complet, publiee sur la sortie data.
    --            Elle n'est mise a jour que si le bit de stop est correct,
    --            pour ne jamais exposer un octet a moitie recu.
    signal data_reg : std_logic_vector(7 downto 0) :=
        (others => '0');

    -- Registres des impulsions de sortie valid et frame_error.
    signal valid_reg : std_logic := '0';
    signal error_reg : std_logic := '0';

begin

    -- Les sorties sont directement les registres internes.
    data        <= data_reg;
    valid       <= valid_reg;
    frame_error <= error_reg;

    -- -------------------------------------------------------------------------
    -- Synchronisation de l'entree UART
    -- A chaque front d'horloge, la valeur avance d'une bascule :
    --   rx -> rx_meta -> rx_sync -> rx_prev
    -- -------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            rx_meta <= rx;
            rx_sync <= rx_meta;
            rx_prev <= rx_sync;
        end if;
    end process;

    -- -------------------------------------------------------------------------
    -- Machine d'etats UART
    -- -------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then

            -- Par defaut, les impulsions retombent a '0'. Elles ne valent '1'
            -- que pendant le cycle ou elles sont explicitement mises a '1'
            -- plus bas (dans l'etat STOP) : ce sont donc des impulsions
            -- d'un seul cycle.
            valid_reg <= '0';
            error_reg <= '0';

            if rst = '1' then
                -- Reset : retour a l'attente, compteurs remis a zero.
                state   <= IDLE;
                clk_cnt <= 0;
                bit_idx <= 0;

            else
                case state is

                    -- ---------------------------------------------------------
                    when IDLE =>
                        clk_cnt <= 0;

                        -- Detection du front descendant : la ligne valait '1'
                        -- au cycle precedent et vaut '0' maintenant. C'est le
                        -- debut du bit de start.
                        if rx_prev = '1' and rx_sync = '0' then
                            state <= START;
                        end if;

                    -- ---------------------------------------------------------
                    when START =>
                        -- On attend une demi-periode de bit ((868-1)/2 = 433
                        -- cycles) pour se placer au milieu du bit de start.
                        if clk_cnt = (CLKS_PER_BIT-1)/2 then
                            clk_cnt <= 0;

                            if rx_sync = '0' then
                                -- La ligne est toujours a '0' : vrai bit de
                                -- start. On va lire les donnees. Comme on est
                                -- au milieu du start, attendre ensuite une
                                -- periode complete nous place au milieu de b0.
                                bit_idx <= 0;
                                state <= DATA_BITS;
                            else
                                -- La ligne est remontee : c'etait un parasite
                                -- trop court. On l'ignore.
                                state <= IDLE;
                            end if;

                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                    -- ---------------------------------------------------------
                    when DATA_BITS =>
                        -- Une periode de bit complete apres la lecture
                        -- precedente, on est au milieu du bit suivant.
                        if clk_cnt = CLKS_PER_BIT-1 then
                            clk_cnt <= 0;

                            -- UART : LSB en premier. Le 1er bit recu va dans
                            -- shreg(0), le 8e dans shreg(7).
                            shreg(bit_idx) <= rx_sync;

                            if bit_idx = 7 then
                                -- Les 8 bits sont lus : reste le bit de stop.
                                state <= STOP;
                            else
                                bit_idx <= bit_idx + 1;
                            end if;

                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                    -- ---------------------------------------------------------
                    when STOP =>
                        -- Lecture au milieu du bit de stop.
                        if clk_cnt = CLKS_PER_BIT-1 then
                            clk_cnt <= 0;
                            state <= IDLE;   -- pret pour l'octet suivant

                            if rx_sync = '1' then
                                -- Stop correct : on publie l'octet et on
                                -- signale sa presence pendant 1 cycle.
                                data_reg <= shreg;
                                valid_reg <= '1';
                            else
                                -- Stop a '0' : l'octet est faux (en general
                                -- un mauvais debit). On ne le publie pas et
                                -- on previent le Wrapper, qui abandonnera la
                                -- trame en cours.
                                error_reg <= '1';
                            end if;

                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                end case;
            end if;
        end if;
    end process;

end architecture;
