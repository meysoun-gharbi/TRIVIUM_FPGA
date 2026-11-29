
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity Trivium_Core is

    generic (
        ESTREAM_CONV  : boolean := true;
        UNROLL_FACTOR : positive := 8
    );

    port (
        clk     : in std_logic;
        rst     : in std_logic;
        restart : in std_logic;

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

end entity Trivium_Core;


architecture RTL of Trivium_Core is

    -- =====================================================
    -- PARAMETRES GENERIQUES
    -- =====================================================

    constant WARMUP_ROUNDS : integer := 1152;

    constant WARMUP_CYCLES : integer :=
        WARMUP_ROUNDS / UNROLL_FACTOR;

    constant BYTES_PER_STEP : integer :=
        UNROLL_FACTOR / 8;

    subtype state_vector_t is
        std_logic_vector(287 downto 0);

    subtype keystream_vector_t is
        std_logic_vector(UNROLL_FACTOR-1 downto 0);

    constant INIT_PATTERN : state_vector_t :=
        (287 downto 285 => '1', others => '0');

    -- =====================================================
    -- MACHINE A ETATS
    -- =====================================================

    type state_t is (
        LOAD,
        WARMUP,
        RUN,
        FINISH
    );

    signal state : state_t := LOAD;

    -- Etat interne Trivium
    signal s : state_vector_t := INIT_PATTERN;

    signal cfg_count :
        integer range 0 to 19 := 0;

    signal warmup_count :
        integer range 0 to WARMUP_CYCLES-1 := 0;

    -- =====================================================
    -- BUFFER GENERIQUE DE KEYSTREAM
    -- =====================================================

    signal ks_buffer : keystream_vector_t :=
        (others => '0');

    signal ks_remaining :
        integer range 0 to BYTES_PER_STEP := 0;

    -- =====================================================
    -- REGISTRES DE SORTIE
    -- =====================================================

    signal dout_valid_r : std_logic := '0';

    signal dout_data_r :
        std_logic_vector(7 downto 0) :=
        (others => '0');

    signal dout_last_r : std_logic := '0';

    signal din_ready_i : std_logic;

    -- =====================================================
    -- GENERATION PARALLELE DE N BITS
    -- =====================================================

    procedure step_n (
        constant s_in  : in state_vector_t;
        variable s_out : out state_vector_t;
        variable ks    : out keystream_vector_t
    ) is

        variable v : state_vector_t;
        variable t1, t2, t3 : std_logic;
        variable z : std_logic;

    begin

        v := s_in;

        for i in 0 to UNROLL_FACTOR-1 loop

            -- Calcul du bit de keystream

            t1 := v(65) xor v(92);
            t2 := v(161) xor v(176);
            t3 := v(242) xor v(287);

            z := t1 xor t2 xor t3;

            -- Retroactions non lineaires

            t1 := t1 xor
                  (v(90) and v(91)) xor v(170);

            t2 := t2 xor
                  (v(174) and v(175)) xor v(263);

            t3 := t3 xor
                  (v(285) and v(286)) xor v(68);

            -- Mise a jour de l'etat interne

            v := v(286 downto 177) & t2 &
                 v(175 downto 93)  & t1 &
                 v(91 downto 0)    & t3;

            -- Convention d'ordre des bits

            if ESTREAM_CONV then

                ks(i) := z;

            else

                ks((i/8)*8 + 7 - (i mod 8)) := z;

            end if;

        end loop;

        s_out := v;

    end procedure;

begin

    -- =====================================================
    -- VERIFICATION DU PARAMETRE
    -- =====================================================

    assert UNROLL_FACTOR = 8  or
           UNROLL_FACTOR = 16 or
           UNROLL_FACTOR = 32 or
           UNROLL_FACTOR = 64

        report "UNROLL_FACTOR invalide : utiliser 8,16,32,64"
        severity failure;

    -- =====================================================
    -- INTERFACES VALID / READY
    -- =====================================================

    cfg_ready <= '1'
        when state = LOAD
         and rst = '0'
         and restart = '0'
        else '0';

    din_ready_i <= '1'
        when state = RUN
         and ks_remaining > 0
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

    -- =====================================================
    -- PROCESSUS PRINCIPAL
    -- =====================================================

    main_process : process(clk)

        variable v_s    : state_vector_t;
        variable v_next : state_vector_t;
        variable v_z    : keystream_vector_t;

        variable base : integer;
        variable idx  : integer;

    begin

        if rising_edge(clk) then

            -- =============================================
            -- RESET / RESTART PRIORITAIRE
            -- =============================================

            if rst = '1' or restart = '1' then

                state <= LOAD;

                s <= INIT_PATTERN;

                cfg_count <= 0;
                warmup_count <= 0;

                ks_buffer <= (others => '0');
                ks_remaining <= 0;

                dout_valid_r <= '0';
                dout_data_r <= (others => '0');
                dout_last_r <= '0';

            else

                -- Liberation du registre de sortie

                if dout_valid_r = '1'
                   and dout_ready = '1' then

                    dout_valid_r <= '0';
                    dout_data_r <= (others => '0');
                    dout_last_r <= '0';

                end if;

                case state is

                    -- =====================================
                    -- CHARGEMENT CLE ET IV
                    -- =====================================

                    when LOAD =>

                        if cfg_valid = '1' then

                            v_s := s;

                            if cfg_count < 10 then

                                -- Chargement de la cle

                                idx := cfg_count;

                                if ESTREAM_CONV then

                                    base := 8 * (9 - idx);

                                else

                                    base := 8 * idx;

                                end if;

                            else

                                -- Chargement de l'IV

                                idx := cfg_count - 10;

                                if ESTREAM_CONV then

                                    base := 93 + 8 * (9 - idx);

                                else

                                    base := 93 + 8 * idx;

                                end if;

                            end if;

                            for j in 0 to 7 loop

                                v_s(base + j) :=
                                    cfg_data(7 - j);

                            end loop;

                            s <= v_s;

                            if cfg_count = 19 then

                                cfg_count <= 0;
                                warmup_count <= 0;

                                ks_buffer <= (others => '0');
                                ks_remaining <= 0;

                                state <= WARMUP;

                            else

                                cfg_count <= cfg_count + 1;

                            end if;

                        end if;

                    -- =====================================
                    -- INITIALISATION : 1152 ITERATIONS
                    -- =====================================

                    when WARMUP =>

                        step_n(s, v_next, v_z);

                        s <= v_next;

                        if warmup_count =
                           WARMUP_CYCLES - 1 then

                            warmup_count <= 0;
                            state <= RUN;

                        else

                            warmup_count <= warmup_count + 1;

                        end if;

                    -- =====================================
                    -- GENERATION ET CHIFFREMENT
                    -- =====================================

                    when RUN =>

                        -- Si le buffer est vide,
                        -- generer N nouveaux bits.

                        if ks_remaining = 0 then

                            step_n(s, v_next, v_z);

                            s <= v_next;

                            ks_buffer <= v_z;

                            ks_remaining <= BYTES_PER_STEP;

                        -- Sinon, consommer un octet
                        -- uniquement si le handshake est valide.

                        elsif din_valid = '1'
                          and din_ready_i = '1' then

                            -- Chiffrement / dechiffrement

                            dout_data_r <=
                                din_data xor ks_buffer(7 downto 0);

                            dout_valid_r <= '1';
                            dout_last_r <= din_last;

                            if din_last = '1' then

                                -- Dernier octet du message :
                                -- effacement de l'etat et
                                -- du keystream restant.

                                s <= INIT_PATTERN;

                                ks_buffer <= (others => '0');
                                ks_remaining <= 0;

                                state <= FINISH;

                            else

                                -- Consommation de 8 bits

                                ks_buffer <= std_logic_vector(
                                    shift_right(
                                        unsigned(ks_buffer), 8
                                    )
                                );

                                ks_remaining <= ks_remaining - 1;

                            end if;

                        end if;

                    -- =====================================
                    -- FIN DU MESSAGE
                    -- =====================================

                    when FINISH =>

                        if dout_valid_r = '1'
                           and dout_ready = '1' then

                            dout_valid_r <= '0';
                            dout_data_r <= (others => '0');
                            dout_last_r <= '0';

                            cfg_count <= 0;
                            warmup_count <= 0;

                            s <= INIT_PATTERN;

                            ks_buffer <= (others => '0');
                            ks_remaining <= 0;

                            -- Attente d'une nouvelle cle / IV

                            state <= LOAD;

                        end if;

                end case;

            end if;

        end if;

    end process main_process;

end architecture RTL;
