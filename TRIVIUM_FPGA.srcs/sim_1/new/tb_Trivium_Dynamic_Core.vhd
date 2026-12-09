library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

-- Testbench auto-verifiant de Trivium_Dynamic_Core (derive de tb_Trivium_Core).
-- Le generic FACTOR selectionne le facteur de parallelisation (1, 8, 16, 32, 64).
-- Les entrees sont pilotees sur les fronts DESCENDANTS de l'horloge,
-- les transferts valid/ready sont echantillonnes sur les fronts MONTANTS
-- (comme le fait le DUT). Toute erreur arrete la simulation (severity failure).
entity Trivium_Dynamic_Core_tb is
    generic ( ESTREAM_CONV : boolean := true; FACTOR : integer := 8 );
end entity;

architecture sim of Trivium_Dynamic_Core_tb is
    signal factor_in : std_logic_vector(7 downto 0) := std_logic_vector(to_unsigned(FACTOR, 8));
    signal warm_cnt  : integer := 0;
    signal warm_on   : boolean := false;
    signal clk : std_logic := '0';
    signal rst, restart : std_logic := '1';
    signal cfg_valid, cfg_ready : std_logic := '0';
    signal cfg_data : std_logic_vector(7 downto 0) := (others => '0');
    signal din_valid, din_ready, din_last : std_logic := '0';
    signal din_data : std_logic_vector(7 downto 0) := (others => '0');
    signal dout_valid, dout_last : std_logic;
    signal dout_ready : std_logic := '0';
    signal dout_data : std_logic_vector(7 downto 0);

    type byte_arr is array (natural range <>) of std_logic_vector(7 downto 0);
    type buf_t is array (0 to 255) of std_logic_vector(7 downto 0);
    signal out_buf : buf_t := (others => (others => '0'));
    signal out_cnt : integer := 0;
    signal out_last_buf : std_logic_vector(0 to 255) := (others => '0');

    -- Vecteurs eSTREAM (Trivium 80 bits) : cle, IV, 8 premiers octets de keystream
    constant K1   : byte_arr(0 to 9) := (x"80",x"00",x"00",x"00",x"00",x"00",x"00",x"00",x"00",x"00");
    constant IV1  : byte_arr(0 to 9) := (others => x"00");
    constant EXP1 : byte_arr(0 to 7) := (x"38",x"EB",x"86",x"FF",x"73",x"0D",x"7A",x"9C");
    constant K2   : byte_arr(0 to 9) := (x"00",x"53",x"A6",x"F9",x"4C",x"9F",x"F2",x"45",x"98",x"EB");
    constant IV2  : byte_arr(0 to 9) := (x"0D",x"74",x"DB",x"42",x"A9",x"10",x"77",x"DE",x"45",x"AC");
    constant EXP2 : byte_arr(0 to 7) := (x"F4",x"CD",x"95",x"4A",x"71",x"7F",x"26",x"A7");
    constant ZERO8 : byte_arr(0 to 7) := (others => x"00");
    constant ONES8 : byte_arr(0 to 7) := (others => x"FF");
    -- Vecteur long (100 octets) genere par le modele Python de reference (trivium_ref.py)
    constant KL  : byte_arr(0 to 9) := (x"3C",x"A3",x"34",x"72",x"D7",x"FB",x"E1",x"7A",x"01",x"29");
    constant IVL : byte_arr(0 to 9) := (x"38",x"93",x"32",x"E6",x"05",x"FB",x"A0",x"6B",x"CB",x"80");
    constant PL  : byte_arr(0 to 99) := (x"B2",x"B6",x"C0",x"27",x"AE",x"2D",x"95",x"93",x"EA",x"48",x"9E",x"0C",x"BC",x"BA",x"EC",x"D8",x"2E",x"CC",x"FF",x"3B",x"D9",x"FB",x"CB",x"84",x"D7",x"F5",x"0C",x"72",x"42",x"19",x"34",x"DB",x"F0",x"48",x"F6",x"75",x"3E",x"E9",x"F0",x"80",x"CD",x"9D",x"F5",x"CD",x"DD",x"67",x"96",x"89",x"04",x"10",x"4C",x"EA",x"FA",x"B8",x"66",x"85",x"F8",x"EE",x"FE",x"DE",x"11",x"94",x"A2",x"EA",x"32",x"E0",x"84",x"E7",x"5D",x"D9",x"F5",x"20",x"88",x"FF",x"BD",x"31",x"63",x"D2",x"4A",x"E6",x"07",x"2F",x"00",x"E7",x"2A",x"65",x"7E",x"3D",x"16",x"89",x"B6",x"4F",x"02",x"A0",x"FB",x"45",x"72",x"F2",x"43",x"94");
    constant CL  : byte_arr(0 to 99) := (x"24",x"9E",x"61",x"EF",x"18",x"88",x"9B",x"98",x"B9",x"5F",x"98",x"D7",x"05",x"D6",x"8D",x"73",x"39",x"07",x"AC",x"60",x"BC",x"F6",x"A1",x"60",x"D2",x"CA",x"96",x"A2",x"18",x"F8",x"37",x"2A",x"67",x"A7",x"AF",x"CD",x"BA",x"FF",x"DC",x"EA",x"1E",x"E3",x"61",x"EC",x"4E",x"5D",x"C2",x"4D",x"6C",x"4E",x"22",x"99",x"82",x"28",x"0D",x"23",x"53",x"29",x"AD",x"E2",x"C3",x"14",x"A6",x"5D",x"E6",x"F7",x"4C",x"6E",x"F7",x"FA",x"6E",x"5D",x"88",x"84",x"CF",x"39",x"6B",x"29",x"E1",x"CD",x"37",x"B2",x"B3",x"FC",x"B4",x"F2",x"48",x"29",x"06",x"26",x"92",x"66",x"1C",x"B6",x"79",x"B8",x"B4",x"B6",x"42",x"03");
begin
    clk <= not clk after 5 ns;

    dut : entity work.Trivium_Dynamic_Core
        generic map (ESTREAM_CONV => ESTREAM_CONV)
        port map (clk, rst, restart, factor_in, cfg_valid, cfg_ready, cfg_data,
                  din_valid, din_ready, din_data, din_last,
                  dout_valid, dout_ready, dout_data, dout_last);

    -- aval : dout_ready pseudo-aleatoire (LFSR 16 bits), pilote sur front descendant
    ready_gen : process(clk)
        variable seed : unsigned(15 downto 0) := x"ACE1";
    begin
        if falling_edge(clk) then
            seed := seed(14 downto 0) & (seed(15) xor seed(13) xor seed(12) xor seed(10));
            dout_ready <= seed(3) or seed(7);
        end if;
    end process;

    -- mesure de la latence d'initialisation (warmup + premier octet de keystream)
    warm_meas : process(clk)
        variable n_cfg : integer := 0;
    begin
        if rising_edge(clk) then
            if cfg_valid = '1' and cfg_ready = '1' then
                n_cfg := n_cfg + 1;
                if n_cfg mod 20 = 0 then warm_on <= true; warm_cnt <= 0; end if;
            elsif warm_on then
                if din_ready = '1' then
                    warm_on <= false;
                    report "FACTOR=" & integer'image(FACTOR) & " : premier din_ready "
                           & integer'image(warm_cnt + 1) & " cycles apres la config";
                else
                    warm_cnt <= warm_cnt + 1;
                end if;
            end if;
        end if;
    end process;

    -- enregistreur : note chaque octet reellement transfere (front montant)
    monitor : process(clk)
    begin
        if rising_edge(clk) then
            if dout_valid = '1' and dout_ready = '1' then
                out_buf(out_cnt) <= dout_data;
                out_last_buf(out_cnt) <= dout_last;
                out_cnt <= out_cnt + 1;
            end if;
        end if;
    end process;

    stim : process
        variable seed  : unsigned(15 downto 0) := x"BEEF";
        variable start : integer;

        procedure rnd is begin
            seed := seed(14 downto 0) & (seed(15) xor seed(13) xor seed(12) xor seed(10));
        end procedure;

        -- Entree et sortie des procedures : on est sur un front descendant.
        procedure send_cfg(k, iv : byte_arr) is
        begin
            for i in 0 to 19 loop
                loop rnd; exit when seed(2) = '1'; wait until falling_edge(clk); end loop;
                cfg_valid <= '1';
                if i < 10 then cfg_data <= k(i); else cfg_data <= iv(i-10); end if;
                loop wait until rising_edge(clk); exit when cfg_ready = '1'; end loop;
                wait until falling_edge(clk);
                cfg_valid <= '0';
            end loop;
        end procedure;

        procedure send_msg(pt : byte_arr; n : integer; last : boolean) is
        begin
            for i in 0 to n-1 loop
                loop rnd; exit when seed(1) = '1'; wait until falling_edge(clk); end loop;
                din_valid <= '1'; din_data <= pt(i);
                if last and i = n-1 then din_last <= '1'; else din_last <= '0'; end if;
                loop wait until rising_edge(clk); exit when din_ready = '1'; end loop;
                wait until falling_edge(clk);
                din_valid <= '0'; din_last <= '0';
            end loop;
        end procedure;

        procedure check(name : string; exp : byte_arr; pt : byte_arr; s : integer) is
            variable t : integer := 0;
        begin
            while out_cnt < s + 8 and t < 20000 loop
                wait until falling_edge(clk); t := t + 1;
            end loop;
            -- blocage de l'interface (et non erreur de donnees) ?
            assert out_cnt >= s + 8
                report name & " : timeout, sortie incomplete ("
                       & integer'image(out_cnt - s) & "/8 octets)"
                severity failure;
            for i in 0 to 7 loop
                assert out_buf(s+i) = (exp(i) xor pt(i))
                    report name & " : octet " & integer'image(i) & " incorrect"
                    severity failure;
                -- dout_last doit accompagner exactement le dernier octet
                if i = 7 then
                    assert out_last_buf(s+i) = '1'
                        report name & " : dout_last absent sur le dernier octet"
                        severity failure;
                else
                    assert out_last_buf(s+i) = '0'
                        report name & " : dout_last parasite sur l'octet "
                               & integer'image(i)
                        severity failure;
                end if;
            end loop;
            assert out_cnt = s + 8
                report name & " : nombre d'octets de sortie incorrect"
                severity failure;
            report name & " OK";
        end procedure;
    begin
        wait until falling_edge(clk);
        wait until falling_edge(clk);
        rst <= '0'; restart <= '0';

        -- 1. eSTREAM Set 1 vecteur 0
        start := out_cnt; send_cfg(K1, IV1); send_msg(ZERO8, 8, true);
        check("vecteur 1", EXP1, ZERO8, start);

        -- 2. rechargement enchaine : eSTREAM Set 6 vecteur 0 (IV non nul)
        start := out_cnt; send_cfg(K2, IV2); send_msg(ZERO8, 8, true);
        check("vecteur 2", EXP2, ZERO8, start);

        -- 3. texte non nul : chiffre = clair xor keystream
        start := out_cnt; send_cfg(K1, IV1); send_msg(ONES8, 8, true);
        check("texte FF", EXP1, ONES8, start);

        -- 4. restart en plein message
        send_cfg(K2, IV2); send_msg(ZERO8, 3, false);
        wait until falling_edge(clk); restart <= '1';
        wait for 1 ns;
        assert cfg_ready = '0' and din_ready = '0'
            report "restart : ready non coupes pendant restart" severity failure;
        wait until falling_edge(clk); restart <= '0';
        wait for 1 ns;
        assert dout_valid = '0' report "restart : sortie non videe" severity failure;
        start := out_cnt;                       -- octets deja livres avant restart exclus
        for i in 1 to 20 loop wait until falling_edge(clk); end loop;
        assert out_cnt = start report "restart : octet parasite en sortie" severity failure;
        send_cfg(K1, IV1); send_msg(ZERO8, 8, true);
        check("apres restart", EXP1, ZERO8, start);

        -- 5. message long (100 octets) : plusieurs rechargements du tampon de keystream
        start := out_cnt; send_cfg(KL, IVL); send_msg(PL, PL'length, true);
        for t in 0 to 200000 loop
            exit when out_cnt >= start + CL'length;
            wait until falling_edge(clk);
        end loop;
        assert out_cnt = start + CL'length report "long : nombre d'octets incorrect" severity failure;
        for i in CL'range loop
            assert out_buf(start + i) = CL(i)
                report "long : octet " & integer'image(i) & " incorrect" severity failure;
        end loop;
        assert out_last_buf(start + CL'length - 1) = '1' report "long : dout_last absent" severity failure;
        report "message long 100 octets OK";

        for i in 1 to 20 loop wait until falling_edge(clk); end loop;
        report "TEST PASSED (FACTOR=" & integer'image(FACTOR) & ")";
        std.env.stop;
    end process;
end architecture;