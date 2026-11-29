
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity Key_Sequence_Module is
    generic (
        DATA_LENGTH : integer := 80
    );
    port (
        z      : out std_logic;
        finish : out std_logic;

        clock  : in std_logic;
        init   : in std_logic;
        enable : in std_logic := '1';

        K  : in std_logic_vector(DATA_LENGTH-1 downto 0);
        IV : in std_logic_vector(DATA_LENGTH-1 downto 0)
    );
end entity;

architecture RTL of Key_Sequence_Module is

    constant WARMUP_CYCLES : integer := 1152;

    type state_t is (IDLE, WARMUP, RUN);

    signal state : state_t := IDLE;

    signal s : std_logic_vector(287 downto 0)
        := (others => '0');

    signal cnt : unsigned(10 downto 0)
        := (others => '0');

    signal init_prev : std_logic := '0';

    signal t1_a, t2_a, t3_a : std_logic;
    signal f1, f2, f3 : std_logic;
    signal z_bit : std_logic;

    signal s_next : std_logic_vector(287 downto 0);

begin

    t1_a <= s(65) xor s(92);
    t2_a <= s(161) xor s(176);
    t3_a <= s(242) xor s(287);

    z_bit <= t1_a xor t2_a xor t3_a;

    f1 <= t1_a xor (s(90) and s(91)) xor s(170);
    f2 <= t2_a xor (s(174) and s(175)) xor s(263);
    f3 <= t3_a xor (s(285) and s(286)) xor s(68);

    s_next <=
        s(286 downto 177) & f2 &
        s(175 downto 93)  & f1 &
        s(91 downto 0)   & f3;

    main_process : process(clock)
    begin
        if rising_edge(clock) then

            init_prev <= init;

            if init = '1' and init_prev = '0' then

                s(79 downto 0) <= K(79 downto 0);
                s(92 downto 80) <= (others => '0');

                s(172 downto 93) <= IV(79 downto 0);
                s(176 downto 173) <= (others => '0');

                s(284 downto 177) <= (others => '0');
                s(287 downto 285) <= (others => '1');

                cnt <= (others => '0');
                state <= WARMUP;

            else

                case state is

                    when IDLE =>
                        null;

                    when WARMUP =>

                        s <= s_next;

                        if cnt = to_unsigned(
                            WARMUP_CYCLES - 1,
                            cnt'length
                        ) then

                            state <= RUN;

                        else
                            cnt <= cnt + 1;
                        end if;

                    when RUN =>

                        if enable = '1' then
                            s <= s_next;
                        end if;

                end case;

            end if;
        end if;
    end process;

    z <= z_bit;

    finish <= '1'
        when state = RUN
        else '0';

end architecture RTL;
