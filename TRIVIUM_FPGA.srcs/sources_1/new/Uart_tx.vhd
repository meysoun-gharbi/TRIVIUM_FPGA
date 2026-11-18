library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

-- Emetteur UART 8N1 avec handshake valid/ready : un octet est accepte
-- quand valid = '1' et ready = '1' (ready = emetteur au repos).
entity uart_tx is
    generic ( CLKS_PER_BIT : integer := 868 );
    port (
        clk, rst : in  std_logic;
        valid    : in  std_logic;
        ready    : out std_logic;
        data     : in  std_logic_vector(7 downto 0);
        tx       : out std_logic
    );
end entity;

architecture RTL of uart_tx is
    type st_t is (IDLE, START, DATA_BITS, STOP);
    signal st      : st_t := IDLE;
    signal clk_cnt : integer range 0 to CLKS_PER_BIT-1 := 0;
    signal bit_idx : integer range 0 to 7 := 0;
    signal shreg   : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_r    : std_logic := '1';
begin
    tx    <= tx_r;
    ready <= '1' when st = IDLE and rst = '0' else '0';

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                st <= IDLE; tx_r <= '1'; clk_cnt <= 0; bit_idx <= 0;
            else
                case st is
                    when IDLE =>
                        tx_r <= '1';
                        if valid = '1' then
                            shreg   <= data;
                            clk_cnt <= 0;
                            tx_r    <= '0';            -- bit de start
                            st      <= START;
                        end if;

                    when START =>
                        if clk_cnt = CLKS_PER_BIT-1 then
                            clk_cnt <= 0;
                            tx_r    <= shreg(0);       -- bit 0 (LSB)
                            shreg   <= '1' & shreg(7 downto 1);
                            bit_idx <= 0;
                            st      <= DATA_BITS;
                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                    when DATA_BITS =>
                        if clk_cnt = CLKS_PER_BIT-1 then
                            clk_cnt <= 0;
                            if bit_idx = 7 then
                                tx_r <= '1';           -- stop
                                st   <= STOP;
                            else
                                tx_r    <= shreg(0);
                                shreg   <= '1' & shreg(7 downto 1);
                                bit_idx <= bit_idx + 1;
                            end if;
                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                    when STOP =>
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