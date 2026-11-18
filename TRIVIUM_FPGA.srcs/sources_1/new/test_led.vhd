
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity test_led is
    port (
        clk : in std_logic;
        rst : in std_logic;
        led : out std_logic_vector(3 downto 0)
    );
end entity;

architecture RTL of test_led is
begin
    led(0) <= '1';
    led(1) <= '0';
    led(2) <= rst;
    led(3) <= '0';
end architecture;
