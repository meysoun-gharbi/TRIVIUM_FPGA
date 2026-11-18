
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity UART_TX_Hardware_Test is
    port (
        sw          : in  std_logic;
        uart_tx_pin : out std_logic;
        led         : out std_logic
    );
end entity;

architecture RTL of UART_TX_Hardware_Test is
begin
    uart_tx_pin <= sw;
    led <= sw;
end architecture;
