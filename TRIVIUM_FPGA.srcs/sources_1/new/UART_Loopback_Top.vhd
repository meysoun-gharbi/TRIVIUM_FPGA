
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity UART_Loopback_Top is
    generic (
        CLK_FREQ_HZ : integer := 100_000_000;
        BAUD        : integer := 115200
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        uart_rx_pin : in  std_logic;
        uart_tx_pin : out std_logic;
        led         : out std_logic_vector(3 downto 0)
    );
end entity;

architecture RTL of UART_Loopback_Top is

    constant CLKS_PER_BIT : integer := CLK_FREQ_HZ / BAUD;

    -- Reset synchronise
    signal rst_meta : std_logic := '1';
    signal rst_s    : std_logic := '1';

    -- Reception UART
    signal rx_data  : std_logic_vector(7 downto 0);
    signal rx_valid : std_logic;
    signal rx_error : std_logic;

    -- Transmission UART
    signal tx_data  : std_logic_vector(7 downto 0);
    signal tx_valid : std_logic;
    signal tx_ready : std_logic;

    -- Buffer d'un octet
    signal pending : std_logic := '0';

    signal buffer_data : std_logic_vector(7 downto 0)
        := (others => '0');

    -- LEDs de diagnostic
    signal rx_seen     : std_logic := '0';
    signal tx_seen     : std_logic := '0';
    signal err_overrun : std_logic := '0';
    signal err_frame   : std_logic := '0';

begin

    --------------------------------------------------
    -- Synchronisation du reset BTNC
    --------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            rst_meta <= rst;
            rst_s    <= rst_meta;
        end if;
    end process;

    --------------------------------------------------
    -- Recepteur UART
    --------------------------------------------------
    u_rx : entity work.uart_rx
        generic map (
            CLKS_PER_BIT => CLKS_PER_BIT
        )
        port map (
            clk         => clk,
            rst         => rst_s,
            rx          => uart_rx_pin,
            data        => rx_data,
            valid       => rx_valid,
            frame_error => rx_error
        );

    --------------------------------------------------
    -- Emetteur UART
    --------------------------------------------------
    u_tx : entity work.uart_tx
        generic map (
            CLKS_PER_BIT => CLKS_PER_BIT
        )
        port map (
            clk   => clk,
            rst   => rst_s,
            valid => tx_valid,
            ready => tx_ready,
            data  => tx_data,
            tx    => uart_tx_pin
        );

    --------------------------------------------------
    -- Handshake VALID / READY
    --------------------------------------------------
    tx_valid <= pending;
    tx_data  <= buffer_data;

    --------------------------------------------------
    -- LEDs
    --------------------------------------------------
    led(0) <= '1' when rst_s = '0' else '0';
    led(1) <= rx_seen;
    led(2) <= tx_seen;
    led(3) <= err_frame or err_overrun;

    --------------------------------------------------
    -- Gestion du Loopback
    --------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then

            if rst_s = '1' then

                pending     <= '0';
                buffer_data <= (others => '0');

                rx_seen     <= '0';
                tx_seen     <= '0';

                err_overrun <= '0';
                err_frame   <= '0';

            else

                -- Erreur de trame UART
                if rx_error = '1' then
                    err_frame <= '1';
                end if;

                -- L'emetteur accepte l'octet
                if pending = '1' and tx_ready = '1' then
                    pending <= '0';
                    tx_seen <= '1';
                end if;

                -- Nouvel octet recu
                if rx_valid = '1' then

                    rx_seen <= '1';

                    -- Buffer libre ou libere ce cycle
                    if pending = '0' or tx_ready = '1' then

                        buffer_data <= rx_data;
                        pending <= '1';

                    else
                        -- Buffer plein et TX occupe
                        err_overrun <= '1';
                    end if;

                end if;

            end if;
        end if;
    end process;

end architecture;
