-- =============================================================================
-- Uart_tx.vhd : emetteur UART 8N1 (8 bits de donnees, pas de parite, 1 stop)
-- =============================================================================
--
-- ROLE DANS LE SYSTEME
--   C'est la porte de sortie du FPGA. Le coeur Trivium lui fournit chaque
--   octet chiffre ; l'emetteur l'envoie bit par bit au PC sur le fil RsTx
--   (broche A18), ou le script Host_demo.py le lit.
--
-- FORMAT ENVOYE (identique a celui du recepteur)
--   start ('0') | b0 ... b7 (LSB en premier) | stop ('1'), puis ligne a '1'
--   Chaque bit dure CLKS_PER_BIT = 868 cycles a 100 MHz (115200 bauds).
--   Un octet occupe donc l'emetteur pendant 10 x 868 = 8680 cycles
--   (+ 1 cycle dans IDLE), soit environ 86,8 us.
--
-- POIGNEE DE MAIN valid / ready
--   ready = '1' : l'emetteur est libre (etat IDLE).
--   Un octet est accepte au front d'horloge ou valid = '1' ET ready = '1'.
--   Tant que l'emetteur envoie un octet, ready = '0' : le coeur Trivium garde
--   alors son octet chiffre et attend. Aucun octet n'est perdu.
-- =============================================================================

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

-- Emetteur UART 8N1 avec handshake valid/ready : un octet est accepte
-- quand valid = '1' et ready = '1' (ready = emetteur au repos).
entity uart_tx is
    generic ( CLKS_PER_BIT : integer := 868 );  -- cycles par bit (fourni par le Wrapper)
    port (
        clk, rst : in  std_logic;                    -- horloge 100 MHz, reset synchrone actif a '1'
        valid    : in  std_logic;                    -- '1' : un octet a envoyer est present sur data
        ready    : out std_logic;                    -- '1' : l'emetteur peut accepter un octet
        data     : in  std_logic_vector(7 downto 0); -- octet a envoyer (octet chiffre)
        tx       : out std_logic                     -- ligne serie vers le PC
    );
end entity;

architecture RTL of uart_tx is
    -- Etats de l'emetteur :
    --   IDLE      : ligne au repos ('1'), attente d'un octet
    --   START     : envoi du bit de start ('0')
    --   DATA_BITS : envoi des 8 bits de donnees
    --   STOP      : envoi du bit de stop ('1')
    type st_t is (IDLE, START, DATA_BITS, STOP);
    signal st      : st_t := IDLE;

    -- clk_cnt : compte les cycles d'un bit, pour tenir chaque bit pendant
    --           exactement CLKS_PER_BIT cycles.
    -- bit_idx : nombre de bits de donnees deja envoyes (0 a 7).
    signal clk_cnt : integer range 0 to CLKS_PER_BIT-1 := 0;
    signal bit_idx : integer range 0 to 7 := 0;

    -- shreg : copie de l'octet a envoyer. On envoie toujours shreg(0), puis
    --         on decale le registre d'un cran vers la droite pour amener le
    --         bit suivant en position 0.
    signal shreg   : std_logic_vector(7 downto 0) := (others => '0');

    -- tx_r : registre qui pilote la ligne tx. Passer par un registre evite
    --        les petites impulsions parasites (glitchs) sur la ligne.
    --        Valeur initiale '1' = ligne au repos.
    signal tx_r    : std_logic := '1';
begin
    tx    <= tx_r;

    -- L'emetteur est pret seulement au repos et hors reset.
    ready <= '1' when st = IDLE and rst = '0' else '0';

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Reset : ligne au repos, retour en attente.
                st <= IDLE; tx_r <= '1'; clk_cnt <= 0; bit_idx <= 0;
            else
                case st is
                    -- ---------------------------------------------------------
                    when IDLE =>
                        tx_r <= '1';                   -- ligne au repos
                        -- Ici ready = '1' : si valid = '1', l'octet est
                        -- accepte (c'est le transfert valid/ready).
                        if valid = '1' then
                            shreg   <= data;           -- copie de l'octet
                            clk_cnt <= 0;
                            tx_r    <= '0';            -- bit de start
                            st      <= START;
                        end if;

                    -- ---------------------------------------------------------
                    when START =>
                        -- On tient le bit de start pendant une periode de bit.
                        if clk_cnt = CLKS_PER_BIT-1 then
                            clk_cnt <= 0;
                            tx_r    <= shreg(0);       -- bit 0 (LSB)
                            -- Decalage a droite : shreg(1) passe en shreg(0)
                            -- pour le prochain bit. Le '1' insere a gauche
                            -- n'a pas d'importance (il ne sera jamais envoye).
                            shreg   <= '1' & shreg(7 downto 1);
                            bit_idx <= 0;
                            st      <= DATA_BITS;
                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                    -- ---------------------------------------------------------
                    when DATA_BITS =>
                        -- Chaque bit de donnees est tenu une periode de bit.
                        if clk_cnt = CLKS_PER_BIT-1 then
                            clk_cnt <= 0;
                            if bit_idx = 7 then
                                -- Le 8e bit vient de durer une periode :
                                -- on passe au bit de stop.
                                tx_r <= '1';           -- stop
                                st   <= STOP;
                            else
                                -- Bit suivant.
                                tx_r    <= shreg(0);
                                shreg   <= '1' & shreg(7 downto 1);
                                bit_idx <= bit_idx + 1;
                            end if;
                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                    -- ---------------------------------------------------------
                    when STOP =>
                        -- On tient le bit de stop une periode de bit, puis on
                        -- redevient pret (ready = '1') pour l'octet suivant.
                        if clk_cnt = CLKS_PER_BIT-1 then
                            clk_cnt <= 0;
                            st      <= IDLE;
                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;
                end case;
            end if;
        end if;
    end process;
end architecture;
