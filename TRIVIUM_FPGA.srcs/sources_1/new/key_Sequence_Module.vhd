library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity Key_Sequence_Module is
    Generic ( DATA_LENGTH : integer := 80 );
    Port ( z      : out std_logic;   -- bit de keystream (valide quand finish = '1')
           finish : out std_logic;   -- '1' = initialisation terminée, keystream disponible

           clock : in std_logic;
           init  : in std_logic;     -- front montant = (re)démarrage

           K  : in STD_LOGIC_VECTOR (DATA_LENGTH-1 downto 0);
           IV : in STD_LOGIC_VECTOR (DATA_LENGTH-1 downto 0)
         );
end Key_Sequence_Module;

architecture RTL of Key_Sequence_Module is

    constant INIT_STATE_LENGTH : integer := 288;
    constant WARMUP_CYCLES     : integer := 4 * 288;  -- 1152

    type state_t is (IDLE, WARMUP, RUN);
    signal state     : state_t := IDLE;
    signal s         : std_logic_vector(INIT_STATE_LENGTH-1 downto 0) := (others => '0');
    signal cnt       : unsigned(10 downto 0) := (others => '0');
    signal init_prev : std_logic := '0';

    -- Logique combinatoire de Trivium
    signal t1_a, t2_a, t3_a : std_logic;   -- XOR des deux taps de sortie
    signal f1, f2, f3       : std_logic;   -- bits de rétroaction
    signal z_bit            : std_logic;
    signal s_next           : std_logic_vector(INIT_STATE_LENGTH-1 downto 0);

begin

    t1_a <= s(65)  xor s(92);
    t2_a <= s(161) xor s(176);
    t3_a <= s(242) xor s(287);

    z_bit <= t1_a xor t2_a xor t3_a;

    f1 <= t1_a xor (s(90)  and s(91))  xor s(170);
    f2 <= t2_a xor (s(174) and s(175)) xor s(263);
    f3 <= t3_a xor (s(285) and s(286)) xor s(68);

    -- Décalage des trois registres (A: 0..92, B: 93..176, C: 177..287)
    s_next <= s(286 downto 177) & f2 &
              s(175 downto 93)  & f1 &
              s(91  downto 0)   & f3;

    main_process : process(clock)
    begin
        if rising_edge(clock) then
            init_prev <= init;

            if init = '1' and init_prev = '0' then
                -- Chargement de l'état initial
                s(79  downto 0)   <= K(79 downto 0);
                s(92  downto 80)  <= (others => '0');
                s(172 downto 93)  <= IV(79 downto 0);
                s(176 downto 173) <= (others => '0');
                s(284 downto 177) <= (others => '0');
                s(287 downto 285) <= (others => '1');
                cnt   <= (others => '0');
                state <= WARMUP;
            else
                case state is
                    when IDLE =>
                        null;

                    when WARMUP =>
                        s <= s_next;
                        if cnt = to_unsigned(WARMUP_CYCLES-1, cnt'length) then
                            state <= RUN;
                        else
                            cnt <= cnt + 1;
                        end if;

                    when RUN =>
                        s <= s_next;   -- un bit de keystream par cycle
                end case;
            end if;
        end if;
    end process main_process;

    z      <= z_bit;
    finish <= '1' when state = RUN else '0';

end RTL;