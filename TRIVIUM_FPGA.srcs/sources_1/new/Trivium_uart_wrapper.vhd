library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

-- ============================================================================
-- Trivium_UART_Wrapper : relie Trivium_Core a une liaison UART (Basys 3).
--
-- Trame PC -> carte (8N1) :
--     0xA5 | K[10 octets] | IV[10 octets] | N_hi | N_lo | N octets de message
-- Reponse carte -> PC : N octets (chiffres ou dechiffres), au fil de l'eau.
--
--  * Les octets avant 0xA5 sont ignores (resynchronisation).
--  * N = 0 est invalide : la trame est abandonnee.
--  * Si le PC se tait plus de TIMEOUT_CYCLES au milieu d'une trame, ou si un
--    octet recu a un stop bit invalide, la trame est abandonnee et le coeur
--    est reinitialise (restart).
--  * Un couple cle/IV ne sert que pour UNE trame : le coeur efface son etat a
--    la fin du message, il faut renvoyer cle et IV (avec un IV nouveau) pour
--    la trame suivante.
--  * Pas de controle de flux sur l'UART : le debit de sortie egale celui
--    d'entree, mais un ecart d'horloge PC/FPGA peut, sur de tres longs
--    messages envoyes d'un seul bloc, faire perdre un octet (LED 2).
--
-- LED : 0 = pret (attend 0xA5)   1 = trame en cours
--       2 = erreur RX (octet perdu / stop bit invalide), persistante
--       3 = trame abandonnee (timeout), persistante      (effacees par rst)
-- ============================================================================
entity Trivium_UART_Wrapper is
    generic (
        CLK_FREQ_HZ    : integer := 100_000_000;
        BAUD           : integer := 115_200;
        TIMEOUT_CYCLES : integer := 100_000_000;   -- 1 s a 100 MHz
        ESTREAM_CONV   : boolean := true
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;               -- bouton (asynchrone), actif a '1'
        uart_rx_pin : in  std_logic;
        uart_tx_pin : out std_logic;
        led         : out std_logic_vector(3 downto 0)
    );
end entity;

architecture RTL of Trivium_UART_Wrapper is

    constant CLKS_PER_BIT : integer := CLK_FREQ_HZ / BAUD;
    constant SYNC_BYTE    : std_logic_vector(7 downto 0) := x"A5";

    type state_t is (S_SYNC, S_CFG, S_LEN_H, S_LEN_L, S_DATA);
    signal state : state_t := S_SYNC;

    signal rst_meta, rst_s : std_logic := '1';

    -- UART
    signal rx_d       : std_logic_vector(7 downto 0);
    signal rx_v, rx_fe : std_logic;
    signal tx_ready   : std_logic;

    -- octet recu en attente de prise en charge (1 emplacement)
    signal rx_pending : std_logic := '0';
    signal rx_byte    : std_logic_vector(7 downto 0) := (others => '0');

    -- coeur
    signal core_restart : std_logic := '0';
    signal cfg_valid, cfg_ready : std_logic := '0';
    signal cfg_data  : std_logic_vector(7 downto 0) := (others => '0');
    signal din_valid, din_ready, din_last : std_logic := '0';
    signal din_data  : std_logic_vector(7 downto 0) := (others => '0');
    signal dout_valid, dout_ready : std_logic;
    signal dout_data : std_logic_vector(7 downto 0);

    -- protocole
    signal cfg_cnt     : integer range 0 to 19 := 0;
    signal len_h       : std_logic_vector(7 downto 0) := (others => '0');
    signal remaining   : unsigned(15 downto 0) := (others => '0');
    signal timeout_cnt : integer range 0 to TIMEOUT_CYCLES-1 := 0;
    signal err_rx, err_to : std_logic := '0';

begin

    -- synchronisation du bouton de reset
    process(clk)
    begin
        if rising_edge(clk) then
            rst_meta <= rst;
            rst_s    <= rst_meta;
        end if;
    end process;

    u_rx : entity work.Uart_rx
        generic map ( CLKS_PER_BIT => CLKS_PER_BIT )
        port map ( clk => clk, rst => rst_s, rx => uart_rx_pin,
                   data => rx_d, valid => rx_v, frame_error => rx_fe );

    u_tx : entity work.Uart_tx
        generic map ( CLKS_PER_BIT => CLKS_PER_BIT )
        port map ( clk => clk, rst => rst_s, valid => dout_valid,
                   ready => tx_ready, data => dout_data, tx => uart_tx_pin );

    -- le rythme de sortie est dicte par l'emetteur UART
    dout_ready <= tx_ready;

    u_core : entity work.Trivium_Core
        generic map ( ESTREAM_CONV => ESTREAM_CONV )
        port map ( clk => clk, rst => rst_s, restart => core_restart,
                   cfg_valid => cfg_valid, cfg_ready => cfg_ready, cfg_data => cfg_data,
                   din_valid => din_valid, din_ready => din_ready,
                   din_data => din_data, din_last => din_last,
                   dout_valid => dout_valid, dout_ready => dout_ready,
                   dout_data => dout_data, dout_last => open );

    led(0) <= '1' when state = S_SYNC else '0';
    led(1) <= '1' when state /= S_SYNC else '0';
    led(2) <= err_rx;
    led(3) <= err_to;

    main : process(clk)
        variable take  : std_logic;
        variable abort : std_logic;
    begin
        if rising_edge(clk) then
            take  := '0';
            abort := '0';
            core_restart <= '0';

            if rst_s = '1' then
                state <= S_SYNC;  rx_pending <= '0';
                cfg_valid <= '0'; din_valid <= '0'; din_last <= '0';
                cfg_cnt <= 0;     timeout_cnt <= 0;
                err_rx <= '0';    err_to <= '0';
            else
                case state is

                    when S_SYNC =>
                        if rx_pending = '1' then
                            take := '1';
                            if rx_byte = SYNC_BYTE then
                                cfg_cnt <= 0;
                                state   <= S_CFG;
                            end if;
                        end if;

                    -- 20 octets (cle puis IV) vers le canal cfg du coeur
                    when S_CFG =>
                        if cfg_valid = '1' then
                            if cfg_ready = '1' then              -- transfert effectue
                                cfg_valid <= '0';
                                if cfg_cnt = 19 then
                                    state <= S_LEN_H;
                                else
                                    cfg_cnt <= cfg_cnt + 1;
                                end if;
                            end if;
                        elsif rx_pending = '1' then
                            take := '1';
                            cfg_data  <= rx_byte;
                            cfg_valid <= '1';
                        end if;

                    when S_LEN_H =>
                        if rx_pending = '1' then
                            take  := '1';
                            len_h <= rx_byte;
                            state <= S_LEN_L;
                        end if;

                    when S_LEN_L =>
                        if rx_pending = '1' then
                            take := '1';
                            if (len_h & rx_byte) = x"0000" then
                                abort := '1';                    -- longueur nulle
                            else
                                remaining <= unsigned(len_h & rx_byte);
                                state     <= S_DATA;
                            end if;
                        end if;

                    -- message : un octet UART -> un octet vers le coeur
                    when S_DATA =>
                        if din_valid = '1' then
                            if din_ready = '1' then              -- transfert effectue
                                din_valid <= '0';
                                remaining <= remaining - 1;
                                if remaining = 1 then
                                    state <= S_SYNC;
                                end if;
                            end if;
                        elsif rx_pending = '1' then
                            take := '1';
                            din_data  <= rx_byte;
                            din_valid <= '1';
                            if remaining = 1 then din_last <= '1';
                            else                  din_last <= '0';
                            end if;
                        end if;

                end case;

                -- stop bit invalide en cours de trame
                if rx_fe = '1' then
                    err_rx <= '1';
                    if state /= S_SYNC then abort := '1'; end if;
                end if;

                -- le PC se tait au milieu d'une trame
                if state = S_SYNC or take = '1' or rx_pending = '1'
                   or cfg_valid = '1' or din_valid = '1' then
                    timeout_cnt <= 0;
                elsif timeout_cnt = TIMEOUT_CYCLES - 1 then
                    abort  := '1';
                    err_to <= '1';
                else
                    timeout_cnt <= timeout_cnt + 1;
                end if;

                if abort = '1' then
                    state        <= S_SYNC;
                    core_restart <= '1';
                    cfg_valid    <= '0';
                    din_valid    <= '0';
                    din_last     <= '0';
                    rx_pending   <= '0';
                    cfg_cnt      <= 0;
                    timeout_cnt  <= 0;
                end if;

                -- emplacement de reception (un octet d'avance)
                if take = '1' then
                    rx_pending <= '0';
                end if;
                if rx_v = '1' then
                    if rx_pending = '1' and take = '0' then
                        err_rx <= '1';                           -- octet perdu (overrun)
                    else
                        rx_pending <= '1';
                        rx_byte    <= rx_d;
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture;