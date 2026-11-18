
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity uart_rx is
    generic (
        CLKS_PER_BIT : integer := 868
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        rx          : in  std_logic;
        data        : out std_logic_vector(7 downto 0);
        valid       : out std_logic;
        frame_error : out std_logic
    );
end entity;

architecture RTL of uart_rx is

    type state_t is (IDLE, START, DATA_BITS, STOP);
    signal state : state_t := IDLE;

    signal rx_meta : std_logic := '1';
    signal rx_sync : std_logic := '1';
    signal rx_prev : std_logic := '1';

    signal clk_cnt : integer range 0 to CLKS_PER_BIT-1 := 0;
    signal bit_idx : integer range 0 to 7 := 0;

    signal shreg : std_logic_vector(7 downto 0) :=
        (others => '0');

    signal data_reg : std_logic_vector(7 downto 0) :=
        (others => '0');

    signal valid_reg : std_logic := '0';
    signal error_reg : std_logic := '0';

begin

    data        <= data_reg;
    valid       <= valid_reg;
    frame_error <= error_reg;

    -- Synchronisation de l'entree UART
    process(clk)
    begin
        if rising_edge(clk) then
            rx_meta <= rx;
            rx_sync <= rx_meta;
            rx_prev <= rx_sync;
        end if;
    end process;

    -- Machine d'etats UART
    process(clk)
    begin
        if rising_edge(clk) then

            valid_reg <= '0';
            error_reg <= '0';

            if rst = '1' then
                state   <= IDLE;
                clk_cnt <= 0;
                bit_idx <= 0;

            else
                case state is

                    when IDLE =>
                        clk_cnt <= 0;

                        -- Detection du front descendant
                        if rx_prev = '1' and rx_sync = '0' then
                            state <= START;
                        end if;

                    when START =>
                        -- Verification au milieu du START
                        if clk_cnt = (CLKS_PER_BIT-1)/2 then
                            clk_cnt <= 0;

                            if rx_sync = '0' then
                                bit_idx <= 0;
                                state <= DATA_BITS;
                            else
                                state <= IDLE;
                            end if;

                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                    when DATA_BITS =>
                        if clk_cnt = CLKS_PER_BIT-1 then
                            clk_cnt <= 0;

                            -- UART : LSB en premier
                            shreg(bit_idx) <= rx_sync;

                            if bit_idx = 7 then
                                state <= STOP;
                            else
                                bit_idx <= bit_idx + 1;
                            end if;

                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                    when STOP =>
                        if clk_cnt = CLKS_PER_BIT-1 then
                            clk_cnt <= 0;
                            state <= IDLE;

                            if rx_sync = '1' then
                                data_reg <= shreg;
                                valid_reg <= '1';
                            else
                                error_reg <= '1';
                            end if;

                        else
                            clk_cnt <= clk_cnt + 1;
                        end if;

                end case;
            end if;
        end if;
    end process;

end architecture;
