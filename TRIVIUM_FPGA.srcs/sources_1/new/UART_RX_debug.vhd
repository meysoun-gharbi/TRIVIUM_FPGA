
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity UART_RX_Debug is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        uart_rx_pin : in  std_logic;
        led         : out std_logic_vector(3 downto 0)
    );
end entity;

architecture RTL of UART_RX_Debug is

    signal rx_meta, rx_sync : std_logic := '1';
    signal rx_previous : std_logic := '1';

    signal activity : std_logic := '0';
    signal rx_valid : std_logic;
    signal rx_error : std_logic;
    signal rx_data  : std_logic_vector(7 downto 0);

    signal valid_seen : std_logic := '0';
    signal error_seen : std_logic := '0';

begin

    -- Synchronisation de RX
    process(clk)
    begin
        if rising_edge(clk) then
            rx_meta <= uart_rx_pin;
            rx_sync <= rx_meta;

            if rst = '1' then
                rx_previous <= '1';
                activity <= '0';
                valid_seen <= '0';
                error_seen <= '0';
            else
                rx_previous <= rx_sync;

                if rx_previous = '1' and rx_sync = '0' then
                    activity <= '1';
                end if;

                if rx_valid = '1' then
                    valid_seen <= '1';
                end if;

                if rx_error = '1' then
                    error_seen <= '1';
                end if;
            end if;
        end if;
    end process;

    u_rx : entity work.uart_rx
        generic map (
            CLKS_PER_BIT => 868
        )
        port map (
            clk         => clk,
            rst         => rst,
            rx          => uart_rx_pin,
            data        => rx_data,
            valid       => rx_valid,
            frame_error => rx_error
        );

    led(0) <= rx_sync;     -- Niveau de la ligne RX
    led(1) <= activity;    -- Une transition descendante a ete detectee
    led(2) <= valid_seen;  -- Au moins un octet valide recu
    led(3) <= error_seen;  -- Erreur UART detectee

end architecture;
