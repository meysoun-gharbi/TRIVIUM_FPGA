
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity Trivium_Sequential_Adapter is
    generic (
        ESTREAM_CONV : boolean := true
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
end entity;

architecture RTL of Trivium_Sequential_Adapter is

    type state_t is (
        LOAD,
        START_CORE,
        WAIT_WARMUP,
        IDLE_BYTE,
        GENERATE_BYTE,
        OUTPUT_BYTE
    );

    signal state : state_t := LOAD;

    signal key_reg : std_logic_vector(79 downto 0)
        := (others => '0');

    signal iv_reg : std_logic_vector(79 downto 0)
        := (others => '0');

    signal cfg_count : integer range 0 to 19 := 0;
    signal bit_count : integer range 0 to 7 := 0;

    signal input_byte : std_logic_vector(7 downto 0)
        := (others => '0');

    signal input_last : std_logic := '0';

    signal ks_byte : std_logic_vector(7 downto 0)
        := (others => '0');

    signal result_byte : std_logic_vector(7 downto 0)
        := (others => '0');

    signal result_last : std_logic := '0';

    signal z, finish : std_logic;
    signal core_init, core_enable : std_logic;

begin

    -- =====================================================
    -- Interface de configuration
    -- =====================================================

    cfg_ready <= '1'
        when state = LOAD
         and rst = '0'
         and restart = '0'
        else '0';

    -- =====================================================
    -- Interface d'entree
    -- =====================================================

    din_ready <= '1'
        when state = IDLE_BYTE
         and rst = '0'
         and restart = '0'
        else '0';

    -- =====================================================
    -- Interface de sortie
    -- =====================================================

    dout_valid <= '1'
        when state = OUTPUT_BYTE
         and rst = '0'
         and restart = '0'
        else '0';

    dout_data <= result_byte;
    dout_last <= result_last;

    -- =====================================================
    -- Controle du generateur Trivium
    -- =====================================================

    core_init <= '1'
        when state = START_CORE
         and rst = '0'
         and restart = '0'
        else '0';

    core_enable <= '1'
        when state = GENERATE_BYTE
         and rst = '0'
         and restart = '0'
        else '0';

    -- =====================================================
    -- Generateur Trivium sequentiel
    -- =====================================================

    u_seq : entity work.Key_Sequence_Module
        generic map (
            DATA_LENGTH => 80
        )
        port map (
            z      => z,
            finish => finish,
            clock  => clk,
            init   => core_init,
            enable => core_enable,
            K      => key_reg,
            IV     => iv_reg
        );

    -- =====================================================
    -- Machine a etats
    -- =====================================================

    process(clk)

        variable tmp : std_logic_vector(7 downto 0);
        variable pos : integer;

    begin

        if rising_edge(clk) then

            if rst = '1' or restart = '1' then

                state <= LOAD;

                cfg_count <= 0;
                bit_count <= 0;

                key_reg <= (others => '0');
                iv_reg <= (others => '0');

                input_byte <= (others => '0');
                input_last <= '0';

                ks_byte <= (others => '0');

                result_byte <= (others => '0');
                result_last <= '0';

            else

                case state is

                    -- =====================================
                    -- Chargement de la cle et de l'IV
                    -- =====================================

                    when LOAD =>

                        if cfg_valid = '1' then

                            if cfg_count < 10 then

                                if ESTREAM_CONV then
                                    pos := 8 * (9 - cfg_count);
                                else
                                    pos := 8 * cfg_count;
                                end if;

                                for j in 0 to 7 loop
                                    key_reg(pos+j)
                                        <= cfg_data(7-j);
                                end loop;

                            else

                                if ESTREAM_CONV then
                                    pos := 8 * (19 - cfg_count);
                                else
                                    pos := 8 * (cfg_count - 10);
                                end if;

                                for j in 0 to 7 loop
                                    iv_reg(pos+j)
                                        <= cfg_data(7-j);
                                end loop;

                            end if;

                            if cfg_count = 19 then

                                cfg_count <= 0;
                                state <= START_CORE;

                            else

                                cfg_count <= cfg_count + 1;

                            end if;

                        end if;

                    -- =====================================
                    -- Initialisation du generateur
                    -- =====================================

                    when START_CORE =>

                        state <= WAIT_WARMUP;

                    -- =====================================
                    -- Attente des 1152 iterations
                    -- =====================================

                    when WAIT_WARMUP =>

                        if finish = '1' then
                            state <= IDLE_BYTE;
                        end if;

                    -- =====================================
                    -- Reception d'un octet
                    -- =====================================

                    when IDLE_BYTE =>

                        if din_valid = '1' then

                            input_byte <= din_data;
                            input_last <= din_last;

                            ks_byte <= (others => '0');
                            bit_count <= 0;

                            state <= GENERATE_BYTE;

                        end if;

                    -- =====================================
                    -- Generation de 8 bits de keystream
                    -- =====================================

                    when GENERATE_BYTE =>

                        tmp := ks_byte;

                        if ESTREAM_CONV then

                            tmp(bit_count) := z;

                        else

                            tmp(7-bit_count) := z;

                        end if;

                        ks_byte <= tmp;

                        if bit_count = 7 then

                            -- Chiffrement / dechiffrement
                            result_byte <= input_byte xor tmp;
                            result_last <= input_last;

                            state <= OUTPUT_BYTE;

                        else

                            bit_count <= bit_count + 1;

                        end if;

                    -- =====================================
                    -- Transmission du resultat
                    -- =====================================

                    when OUTPUT_BYTE =>

                        if dout_ready = '1' then

                            if input_last = '1' then

                                -- Dernier octet accepte
                                -- Nettoyage des registres
                                -- de l'adaptateur

                                key_reg <= (others => '0');
                                iv_reg <= (others => '0');

                                cfg_count <= 0;
                                bit_count <= 0;

                                input_byte <= (others => '0');
                                input_last <= '0';

                                ks_byte <= (others => '0');

                                result_byte <= (others => '0');
                                result_last <= '0';

                                -- CORRECTION :
                                -- Attente d'une nouvelle trame

                                state <= LOAD;

                            else

                                state <= IDLE_BYTE;

                            end if;

                        end if;

                end case;

            end if;

        end if;

    end process;

end architecture RTL;
