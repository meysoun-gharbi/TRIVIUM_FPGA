library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity Trivium_UART_Wrapper is

    generic (
        CLK_FREQ_HZ    : integer := 100_000_000;
        BAUD           : integer := 115_200;
        TIMEOUT_CYCLES : integer := 100_000_000;
        ESTREAM_CONV   : boolean := true
    );

    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        uart_rx_pin : in  std_logic;
        uart_tx_pin : out std_logic;
        led         : out std_logic_vector(3 downto 0)
    );

end entity Trivium_UART_Wrapper;

architecture RTL of Trivium_UART_Wrapper is

    constant CLKS_PER_BIT : integer := CLK_FREQ_HZ / BAUD;
    constant SYNC_BYTE : std_logic_vector(7 downto 0) := x"A5";

    type state_t is (
        S_SYNC,
        S_MODE,
        S_CFG,
        S_LEN_H,
        S_LEN_L,
        S_DATA
    );

    signal state : state_t := S_SYNC;

    signal rst_meta : std_logic := '1';
    signal rst_s : std_logic := '1';

    signal rx_d : std_logic_vector(7 downto 0);
    signal rx_v : std_logic;
    signal rx_fe : std_logic;

    signal tx_ready : std_logic;

    signal rx_pending : std_logic := '0';
    signal rx_byte : std_logic_vector(7 downto 0) := (others => '0');

    signal core_restart : std_logic := '0';

    signal factor_byte : std_logic_vector(7 downto 0) := x"08";

    signal cfg_valid : std_logic := '0';
    signal cfg_ready : std_logic;
    signal cfg_data : std_logic_vector(7 downto 0) := (others => '0');

    signal din_valid : std_logic := '0';
    signal din_ready : std_logic;
    signal din_last : std_logic := '0';
    signal din_data : std_logic_vector(7 downto 0) := (others => '0');

    signal dout_valid : std_logic;
    signal dout_ready : std_logic;
    signal dout_data : std_logic_vector(7 downto 0);
    signal dout_last : std_logic;

    signal cfg_cnt : integer range 0 to 19 := 0;

    signal len_h : std_logic_vector(7 downto 0) := (others => '0');

    signal remaining : unsigned(15 downto 0) := (others => '0');

    signal timeout_cnt : integer range 0 to TIMEOUT_CYCLES-1 := 0;

    signal err_rx : std_logic := '0';
    signal err_to : std_logic := '0';

begin

    process(clk)
    begin

        if rising_edge(clk) then

            rst_meta <= rst;
            rst_s <= rst_meta;

        end if;

    end process;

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

    dout_ready <= tx_ready;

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

    led(0) <= '1' when state = S_SYNC else '0';
    led(1) <= '1' when state /= S_SYNC else '0';
    led(2) <= err_rx;
    led(3) <= err_to;

    main : process(clk)

        variable take : std_logic;
        variable abort_frame : std_logic;

    begin

        if rising_edge(clk) then

            take := '0';
            abort_frame := '0';

            core_restart <= '0';

            if rst_s = '1' then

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

                case state is

                    when S_SYNC =>

                        if rx_pending = '1' then

                            take := '1';

                            if rx_byte = SYNC_BYTE then
                                state <= S_MODE;
                            end if;

                        end if;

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

                    when S_CFG =>

                        if cfg_valid = '1' then

                            if cfg_ready = '1' then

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

                    when S_LEN_H =>

                        if rx_pending = '1' then

                            take := '1';
                            len_h <= rx_byte;
                            state <= S_LEN_L;

                        end if;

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

                    when S_DATA =>

                        if din_valid = '1' then

                            if din_ready = '1' then

                                din_valid <= '0';
                                din_last <= '0';

                                remaining <= remaining - 1;

                                if remaining = 1 then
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

                -- One-byte RX holding register.

                if take = '1' then
                    rx_pending <= '0';
                end if;

                if rx_v = '1' then

                    if rx_pending = '1' and take = '0' then

                        err_rx <= '1';
                        abort_frame := '1';

                    else

                        rx_byte <= rx_d;
                        rx_pending <= '1';

                    end if;

                end if;

                if rx_fe = '1' then

                    err_rx <= '1';
                    abort_frame := '1';

                end if;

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