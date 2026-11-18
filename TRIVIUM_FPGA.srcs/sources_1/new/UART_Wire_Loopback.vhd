
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity UART_Wire_Loopback is
    port (
        clk         : in  std_logic;
        uart_rx_pin : in  std_logic;
        uart_tx_pin : out std_logic;
        led         : out std_logic_vector(3 downto 0)
    );
end entity;

architecture RTL of UART_Wire_Loopback is
    signal rx_meta : std_logic := '1';
    signal rx_sync : std_logic := '1';
    signal rx_prev : std_logic := '1';
    signal activity : std_logic := '0';
begin

    -- Echo direct du signal UART
    uart_tx_pin <= uart_rx_pin;

    -- Diagnostic
    process(clk)
    begin
        if rising_edge(clk) then
            rx_meta <= uart_rx_pin;
            rx_sync <= rx_meta;
            rx_prev <= rx_sync;

            if rx_prev = '1' and rx_sync = '0' then
                activity <= '1';
            end if;
        end if;
    end process;

    led(0) <= '1';
    led(1) <= activity;
    led(2) <= rx_sync;
    led(3) <= '0';

end architecture;
