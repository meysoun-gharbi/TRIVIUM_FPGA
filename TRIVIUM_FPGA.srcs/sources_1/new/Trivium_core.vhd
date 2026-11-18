library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

-- ============================================================================
-- Trivium_Core : chiffrement/dechiffrement par flot, 1 octet par transfert,
-- interfaces valid/ready (style AXI-Stream) pour integration SoC.
--
-- Utilisation :
--   1. cfg_*  : 10 octets de cle puis 10 octets d'IV (pauses libres)
--   2. le coeur s'initialise seul (144 cycles, 8 pas Trivium par cycle)
--   3. din_* / dout_* : flux de message, pauses libres des deux cotes.
--      La sortie est decalee d'un cycle (au minimum) par rapport a l'entree :
--      c'est dout_valid qui indique quand une donnee est disponible.
--   4. l'octet marque din_last termine le message ; le coeur attend que ce
--      dernier octet soit consomme, efface l'etat, puis accepte une NOUVELLE
--      cle/IV (ne jamais reutiliser un couple cle/IV).
--   restart : abandonne l'operation en cours (etat et sortie effaces).
--
-- Convention (ESTREAM_CONV = true), validee sur les vecteurs eSTREAM
-- (Set 1 vecteur 0 et Set 6 vecteur 0) :
--   - octet n de la cle/IV envoye en n-ieme position (octet 0 en premier),
--     place aux bits hauts du registre ; bit 7 de l'octet = bit de poids
--     le plus faible du groupe
--   - 1er bit de keystream = bit 0 (LSB) du 1er octet de sortie
-- ESTREAM_CONV = false : octet 0 -> bits 0..7, MSB-first, sortie MSB-first.
-- ============================================================================
entity Trivium_Core is
    generic (
        ESTREAM_CONV : boolean := true
    );
    port (
        clk     : in std_logic;
        rst     : in std_logic;   -- reset synchrone, actif a '1'
        restart : in std_logic;   -- abandon, actif a '1'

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

    constant WARMUP_CYCLES : integer := 144;   -- 1152 pas / 8

    -- A : bits 0..92, B : bits 93..176, C : bits 177..287
    constant INIT_PATTERN : std_logic_vector(287 downto 0) :=
        (287 downto 285 => '1', others => '0');

    type state_t is (LOAD, WARMUP, RUN, FINISH);
    signal state : state_t := LOAD;

    signal s            : std_logic_vector(287 downto 0) := INIT_PATTERN;
    signal cfg_count    : integer range 0 to 19  := 0;
    signal warmup_count : integer range 0 to 143 := 0;

    signal dout_valid_r : std_logic := '0';
    signal dout_data_r  : std_logic_vector(7 downto 0) := (others => '0');
    signal dout_last_r  : std_logic := '0';
    signal din_ready_i  : std_logic;

    -- 8 pas de Trivium en un cycle
    procedure step8 (
        constant s_in  : in  std_logic_vector(287 downto 0);
        variable s_out : out std_logic_vector(287 downto 0);
        variable z_out : out std_logic_vector(7 downto 0)
    ) is
        variable v : std_logic_vector(287 downto 0);
        variable t1, t2, t3, zbit : std_logic;
    begin
        v := s_in;
        for i in 0 to 7 loop
            t1 := v(65)  xor v(92);
            t2 := v(161) xor v(176);
            t3 := v(242) xor v(287);
            zbit := t1 xor t2 xor t3;

            if ESTREAM_CONV then
                z_out(i) := zbit;        -- 1er bit en LSB
            else
                z_out(7 - i) := zbit;    -- 1er bit en MSB
            end if;

            t1 := t1 xor (v(90)  and v(91))  xor v(170);
            t2 := t2 xor (v(174) and v(175)) xor v(263);
            t3 := t3 xor (v(285) and v(286)) xor v(68);

            v := v(286 downto 177) & t2 &
                 v(175 downto 93)  & t1 &
                 v(91  downto 0)   & t3;
        end loop;
        s_out := v;
    end procedure;

begin

    cfg_ready <= '1' when state = LOAD and rst = '0' and restart = '0' else '0';

    din_ready_i <= '1' when state = RUN
                        and (dout_valid_r = '0' or dout_ready = '1')
                        and rst = '0' and restart = '0'
                   else '0';
    din_ready <= din_ready_i;

    dout_valid <= dout_valid_r;
    dout_data  <= dout_data_r;
    dout_last  <= dout_last_r;

    main_process : process(clk)
        variable v_s    : std_logic_vector(287 downto 0);
        variable v_next : std_logic_vector(287 downto 0);
        variable v_z    : std_logic_vector(7 downto 0);
        variable base   : integer;
        variable idx    : integer;
    begin
        if rising_edge(clk) then

            if rst = '1' or restart = '1' then
                state        <= LOAD;
                s            <= INIT_PATTERN;
                cfg_count    <= 0;
                warmup_count <= 0;
                dout_valid_r <= '0';
                dout_data_r  <= (others => '0');
                dout_last_r  <= '0';

            else
                -- sortie consommee : le registre se libere (peut etre
                -- reecrit plus bas dans le meme cycle)
                if dout_valid_r = '1' and dout_ready = '1' then
                    dout_valid_r <= '0';
                end if;

                case state is

                    when LOAD =>
                        if cfg_valid = '1' then
                            v_s := s;
                            if cfg_count < 10 then
                                idx := cfg_count;            -- cle
                                if ESTREAM_CONV then
                                    base := 8 * (9 - idx);
                                else
                                    base := 8 * idx;
                                end if;
                            else
                                idx := cfg_count - 10;       -- IV
                                if ESTREAM_CONV then
                                    base := 93 + 8 * (9 - idx);
                                else
                                    base := 93 + 8 * idx;
                                end if;
                            end if;

                            for j in 0 to 7 loop
                                v_s(base + j) := cfg_data(7 - j);
                            end loop;
                            s <= v_s;

                            if cfg_count = 19 then
                                cfg_count    <= 0;
                                warmup_count <= 0;
                                state        <= WARMUP;
                            else
                                cfg_count <= cfg_count + 1;
                            end if;
                        end if;

                    when WARMUP =>
                        v_s := s;
                        step8(v_s, v_next, v_z);
                        s <= v_next;
                        if warmup_count = WARMUP_CYCLES - 1 then
                            warmup_count <= 0;
                            state        <= RUN;
                        else
                            warmup_count <= warmup_count + 1;
                        end if;

                    when RUN =>
                        if din_valid = '1' and din_ready_i = '1' then
                            v_s := s;
                            step8(v_s, v_next, v_z);
                            dout_data_r  <= din_data xor v_z;
                            dout_last_r  <= din_last;
                            dout_valid_r <= '1';
                            if din_last = '1' then
                                s     <= INIT_PATTERN;   -- efface la cle
                                state <= FINISH;
                            else
                                s <= v_next;
                            end if;
                        end if;

                    when FINISH =>
                        -- attend la livraison du dernier octet
                        if dout_valid_r = '1' and dout_ready = '1' then
                            dout_last_r <= '0';
                            state       <= LOAD;
                        end if;

                end case;
            end if;
        end if;
    end process main_process;

end architecture RTL;