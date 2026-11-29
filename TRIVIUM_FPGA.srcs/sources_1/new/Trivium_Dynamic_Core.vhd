library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity Trivium_Dynamic_Core is
    generic (
        ESTREAM_CONV : boolean := true
    );
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;
        restart   : in  std_logic;
        factor_in : in  std_logic_vector(7 downto 0);

        cfg_valid : in  std_logic;
        cfg_ready : out std_logic;
        cfg_data  : in  std_logic_vector(7 downto 0);

        din_valid : in  std_logic;
        din_ready : out std_logic;
        din_data  : in  std_logic_vector(7 downto 0);
        din_last  : in  std_logic;

        dout_valid : out std_logic;
        dout_ready : in  std_logic;
        dout_data  : out std_logic_vector(7 downto 0);
        dout_last  : out std_logic
    );
end entity Trivium_Dynamic_Core;

architecture RTL of Trivium_Dynamic_Core is

    constant WARMUP_ROUNDS : integer := 1152;

    subtype state_vector_t is std_logic_vector(287 downto 0);
    subtype keystream_vector_t is std_logic_vector(63 downto 0);

    constant INIT_PATTERN : state_vector_t :=
        (287 downto 285 => '1', others => '0');

    type state_t is (LOAD, WARMUP, RUN, FINISH);
    signal state : state_t := LOAD;

    signal s : state_vector_t := INIT_PATTERN;

    signal active_factor : integer range 1 to 64 := 8;
    signal cfg_count : integer range 0 to 19 := 0;

    signal warmup_done : integer range 0 to WARMUP_ROUNDS := 0;

    signal ks_buffer : keystream_vector_t := (others => '0');
    signal ks_count : integer range 0 to 64 := 0;

    signal dout_valid_r : std_logic := '0';
    signal dout_data_r  : std_logic_vector(7 downto 0) := (others => '0');
    signal dout_last_r  : std_logic := '0';

    signal din_ready_i : std_logic;

    procedure step_dynamic (
        constant s_in : in state_vector_t;
        constant factor : in integer;
        variable s_out : out state_vector_t;
        variable ks_out : out keystream_vector_t
    ) is
        variable v : state_vector_t;
        variable t1, t2, t3 : std_logic;
        variable z : std_logic;
    begin

        v := s_in;
        ks_out := (others => '0');

        for i in 0 to 63 loop

            if i < factor then

                t1 := v(65) xor v(92);
                t2 := v(161) xor v(176);
                t3 := v(242) xor v(287);

                z := t1 xor t2 xor t3;

                t1 := t1 xor (v(90) and v(91)) xor v(170);
                t2 := t2 xor (v(174) and v(175)) xor v(263);
                t3 := t3 xor (v(285) and v(286)) xor v(68);

                v := v(286 downto 177) & t2 &
                     v(175 downto 93) & t1 &
                     v(91 downto 0) & t3;

                if ESTREAM_CONV then
                    ks_out(i) := z;
                else
                    ks_out((i / 8) * 8 + 7 - (i mod 8)) := z;
                end if;

            end if;

        end loop;

        s_out := v;

    end procedure;

begin

    cfg_ready <= '1'
        when state = LOAD and rst = '0' and restart = '0'
        else '0';

    din_ready_i <= '1'
        when state = RUN
         and ks_count >= 8
         and (dout_valid_r = '0' or dout_ready = '1')
         and rst = '0'
         and restart = '0'
        else '0';

    din_ready <= din_ready_i;

    dout_valid <= dout_valid_r
        when rst = '0' and restart = '0'
        else '0';

    dout_data <= dout_data_r;
    dout_last <= dout_last_r;

    main_process : process(clk)

        variable v_s : state_vector_t;
        variable v_next : state_vector_t;
        variable v_ks : keystream_vector_t;
        variable v_buffer : keystream_vector_t;

        variable pos : integer;
        variable decoded_factor : integer range 1 to 64;

    begin

        if rising_edge(clk) then

            if rst = '1' or restart = '1' then

                state <= LOAD;
                s <= INIT_PATTERN;

                active_factor <= 8;
                cfg_count <= 0;
                warmup_done <= 0;

                ks_buffer <= (others => '0');
                ks_count <= 0;

                dout_valid_r <= '0';
                dout_data_r <= (others => '0');
                dout_last_r <= '0';

            else

                if dout_valid_r = '1' and dout_ready = '1' then
                    dout_valid_r <= '0';
                    dout_data_r <= (others => '0');
                    dout_last_r <= '0';
                end if;

                case state is

                    when LOAD =>

                        if cfg_valid = '1' then

                            if cfg_count = 0 then

                                case factor_in is

                                    when x"01" => decoded_factor := 1;
                                    when x"08" => decoded_factor := 8;
                                    when x"10" => decoded_factor := 16;
                                    when x"20" => decoded_factor := 32;
                                    when x"40" => decoded_factor := 64;

                                    when others => decoded_factor := 8;

                                end case;

                                active_factor <= decoded_factor;

                                warmup_done <= 0;
                                ks_buffer <= (others => '0');
                                ks_count <= 0;

                            end if;

                            v_s := s;

                            if cfg_count < 10 then

                                if ESTREAM_CONV then
                                    pos := 8 * (9 - cfg_count);
                                else
                                    pos := 8 * cfg_count;
                                end if;

                            else

                                if ESTREAM_CONV then
                                    pos := 93 + 8 * (19 - cfg_count);
                                else
                                    pos := 93 + 8 * (cfg_count - 10);
                                end if;

                            end if;

                            for j in 0 to 7 loop
                                v_s(pos + j) := cfg_data(7 - j);
                            end loop;

                            s <= v_s;

                            if cfg_count = 19 then

                                cfg_count <= 0;
                                warmup_done <= 0;
                                state <= WARMUP;

                            else

                                cfg_count <= cfg_count + 1;

                            end if;

                        end if;

                    when WARMUP =>

                        step_dynamic(s, active_factor, v_next, v_ks);

                        s <= v_next;

                        if warmup_done + active_factor >= WARMUP_ROUNDS then

                            warmup_done <= WARMUP_ROUNDS;
                            state <= RUN;

                        else

                            warmup_done <= warmup_done + active_factor;

                        end if;

                    when RUN =>

                        if ks_count < 8 then

                            step_dynamic(s, active_factor, v_next, v_ks);

                            s <= v_next;

                            v_buffer := ks_buffer;

                            for i in 0 to 63 loop

                                if i < active_factor then

                                    if ESTREAM_CONV then
                                        pos := ks_count + i;
                                    else
                                        pos := ((ks_count + i) / 8) * 8 +
                                               7 - ((ks_count + i) mod 8);
                                    end if;

                                    v_buffer(pos) := v_ks(i);

                                end if;

                            end loop;

                            ks_buffer <= v_buffer;
                            ks_count <= ks_count + active_factor;

                        elsif din_valid = '1' and din_ready_i = '1' then

                            dout_data_r <= din_data xor ks_buffer(7 downto 0);
                            dout_valid_r <= '1';
                            dout_last_r <= din_last;

                            if din_last = '1' then

                                s <= INIT_PATTERN;
                                ks_buffer <= (others => '0');
                                ks_count <= 0;

                                state <= FINISH;

                            else

                                ks_buffer <= std_logic_vector(
                                    shift_right(unsigned(ks_buffer), 8)
                                );

                                ks_count <= ks_count - 8;

                            end if;

                        end if;

                    when FINISH =>

                        if dout_valid_r = '1' and dout_ready = '1' then

                            state <= LOAD;
                            s <= INIT_PATTERN;

                            cfg_count <= 0;
                            warmup_done <= 0;

                            ks_buffer <= (others => '0');
                            ks_count <= 0;

                            dout_valid_r <= '0';
                            dout_data_r <= (others => '0');
                            dout_last_r <= '0';

                        end if;

                end case;

            end if;

        end if;

    end process;

end architecture RTL;