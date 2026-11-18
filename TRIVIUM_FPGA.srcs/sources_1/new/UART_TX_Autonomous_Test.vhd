
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity UART_TX_Autonomous_Test is
    port (
        clk         : in  std_logic;
        uart_tx_pin : out std_logic;
        led         : out std_logic_vector(1 downto 0)
    );
end entity;

architecture RTL of UART_TX_Autonomous_Test is

    constant CLKS_PER_BIT : integer := 868;
    constant PERIOD_CLKS  : integer := 100_000_000;

    -- UART 8N1 : start + 8 bits + stop
    -- 'A' = 0x41 = 01000001
    -- LSB first
    constant UART_FRAME : std_logic_vector(9 downto 0)
        := "1010000010";

    signal tx_reg : std_logic := '1';

    signal period_cnt : integer range 0 to PERIOD_CLKS-1 := 0;
    signal baud_cnt   : integer range 0 to CLKS_PER_BIT-1 := 0;
    signal bit_idx    : integer range 0 to 9 := 0;

    signal sending : std_logic := '0';
    signal sent    : std_logic := '0';

begin

    uart_tx_pin <= tx_reg;

    led(0) <= sending;
    led(1) <= sent;

    process(clk)
    begin
        if rising_edge(clk) then

            if sending = '0' then

                tx_reg <= '1';
                baud_cnt <= 0;
                bit_idx <= 0;

                if period_cnt = PERIOD_CLKS-1 then
                    period_cnt <= 0;
                    sending <= '1';
                    tx_reg <= UART_FRAME(0);
                else
                    period_cnt <= period_cnt + 1;
                end if;

            else

                if baud_cnt = CLKS_PER_BIT-1 then
                    baud_cnt <= 0;

                    if bit_idx = 9 then
                        sending <= '0';
                        tx_reg <= '1';
                        sent <= '1';
                    else
                        bit_idx <= bit_idx + 1;
                        tx_reg <= UART_FRAME(bit_idx + 1);
                    end if;

                else
                    baud_cnt <= baud_cnt + 1;
                end if;

            end if;

        end if;
    end process;

end architecture;
