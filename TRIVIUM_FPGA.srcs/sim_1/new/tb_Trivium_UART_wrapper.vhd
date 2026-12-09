library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

-- Testbench auto-verifiant du wrapper : le "PC" emet des trames UART bit a bit,
-- un recepteur UART independant relit la ligne TX de la carte.
-- Format de trame : A5 | MODE | KEY(10) | IV(10) | LEN_H | LEN_L | DATA(N)
-- MODE_BYTE selectionne le facteur (x01, x08, x10, x20, x40).
entity Trivium_UART_Wrapper_tb is
    generic ( MODE_BYTE : integer := 16#08#;
              CPB       : integer := 32 );     -- cycles par bit en simulation (>= 24 pour le mode x1 ; 868 = 115200 bauds reels)
end entity;

architecture sim of Trivium_UART_Wrapper_tb is
    constant CLK_PERIOD : time    := 10 ns;
    constant BIT_T      : time    := CPB * CLK_PERIOD;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal rx_line : std_logic := '1';                    -- PC -> carte
    signal tx_line : std_logic;                           -- carte -> PC
    signal led : std_logic_vector(3 downto 0);

    type byte_arr is array (natural range <>) of std_logic_vector(7 downto 0);
    type buf_t is array (0 to 511) of std_logic_vector(7 downto 0);
    signal got     : buf_t;
    signal got_cnt : integer := 0;

    constant K1   : byte_arr(0 to 9) := (x"80",x"00",x"00",x"00",x"00",x"00",x"00",x"00",x"00",x"00");
    constant IV1  : byte_arr(0 to 9) := (others => x"00");
    constant EXP1 : byte_arr(0 to 7) := (x"38",x"EB",x"86",x"FF",x"73",x"0D",x"7A",x"9C");
    constant K2   : byte_arr(0 to 9) := (x"00",x"53",x"A6",x"F9",x"4C",x"9F",x"F2",x"45",x"98",x"EB");
    constant IV2  : byte_arr(0 to 9) := (x"0D",x"74",x"DB",x"42",x"A9",x"10",x"77",x"DE",x"45",x"AC");
    constant ZERO8 : byte_arr(0 to 7) := (others => x"00");
    constant ONES8 : byte_arr(0 to 7) := (others => x"FF");
    constant PTL  : byte_arr(0 to 31) := (x"0B",x"30",x"55",x"7A",x"9F",x"C4",x"E9",x"0E",x"33",x"58",x"7D",x"A2",x"C7",x"EC",x"11",x"36",x"5B",x"80",x"A5",x"CA",x"EF",x"14",x"39",x"5E",x"83",x"A8",x"CD",x"F2",x"17",x"3C",x"61",x"86");
    constant CTL  : byte_arr(0 to 31) := (x"FF",x"FD",x"C0",x"30",x"EE",x"BB",x"CF",x"A9",x"E5",x"CB",x"75",x"92",x"03",x"0B",x"DE",x"3E",x"42",x"78",x"AB",x"C9",x"1D",x"4B",x"0D",x"72",x"E7",x"05",x"0B",x"98",x"AD",x"43",x"EB",x"08");
    constant EXP1N : byte_arr(0 to 7) := (x"C7",x"14",x"79",x"00",x"8C",x"F2",x"85",x"63");
begin
    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.Trivium_UART_Wrapper
        generic map ( CLK_FREQ_HZ => CPB * 1_000_000, BAUD => 1_000_000,
                      TIMEOUT_CYCLES => 190 * CPB, ESTREAM_CONV => true )
        port map ( clk => clk, rst => rst, uart_rx_pin => rx_line,
                   uart_tx_pin => tx_line, led => led );

    -- recepteur UART independant (echantillonne au milieu de chaque bit)
    uart_monitor : process
        variable b : std_logic_vector(7 downto 0);
    begin
        wait until tx_line = '0';
        wait for BIT_T * 3 / 2;
        for i in 0 to 7 loop
            b(i) := tx_line;
            wait for BIT_T;
        end loop;
        assert tx_line = '1' report "TX : stop bit invalide" severity failure;
        got(got_cnt) <= b;
        got_cnt      <= got_cnt + 1;
    end process;

    stim : process
        procedure uart_send(b : std_logic_vector(7 downto 0)) is
        begin
            rx_line <= '0'; wait for BIT_T;
            for i in 0 to 7 loop rx_line <= b(i); wait for BIT_T; end loop;
            rx_line <= '1'; wait for BIT_T;
        end procedure;

        procedure send_frame(k, iv, pt : byte_arr) is
            variable n : std_logic_vector(15 downto 0) :=
                std_logic_vector(to_unsigned(pt'length, 16));
        begin
            uart_send(x"A5");
            uart_send(std_logic_vector(to_unsigned(MODE_BYTE, 8)));
            for i in k'range  loop uart_send(k(i));  end loop;
            for i in iv'range loop uart_send(iv(i)); end loop;
            uart_send(n(15 downto 8));
            uart_send(n(7 downto 0));
            for i in pt'range loop uart_send(pt(i)); end loop;
        end procedure;

        procedure expect(name : string; exp : byte_arr; start : integer) is
            variable waited : time := 0 ns;
            constant LIMIT  : time := (exp'length + 40) * 10 * BIT_T;
        begin
            while got_cnt < start + exp'length and waited < LIMIT loop
                wait for BIT_T; waited := waited + BIT_T;
            end loop;
            assert got_cnt >= start + exp'length
                report name & " : timeout, " & integer'image(got_cnt - start)
                       & "/" & integer'image(exp'length) & " octets recus"
                severity failure;
            for i in 0 to exp'length - 1 loop
                assert got(start + i) = exp(exp'low + i)
                    report name & " : octet " & integer'image(i) & " incorrect"
                    severity failure;
            end loop;
            report name & " OK";
        end procedure;

        variable s0 : integer;
    begin
        wait for 20 * CLK_PERIOD; rst <= '0'; wait for 20 * CLK_PERIOD;
        assert led(0) = '1' report "LED0 : pret attendu apres reset" severity failure;

        -- 1. vecteur eSTREAM 1 via UART
        s0 := got_cnt; send_frame(K1, IV1, ZERO8);
        expect("trame 1 (eSTREAM 1)", EXP1, s0);

        -- 2. deux trames enchainees SANS attendre la reponse : 8 puis 32 octets
        s0 := got_cnt; send_frame(K1, IV1, ZERO8); send_frame(K2, IV2, PTL);
        expect("enchainee A", EXP1, s0);
        expect("enchainee B (32 octets)", CTL, s0 + 8);

        -- 3. octets parasites avant la trame, texte non nul
        uart_send(x"00"); uart_send(x"55"); uart_send(x"FF");
        s0 := got_cnt; send_frame(K1, IV1, ONES8);
        expect("apres octets parasites", EXP1N, s0);

        -- 4. trame interrompue : timeout, puis reprise normale
        uart_send(x"A5"); uart_send(std_logic_vector(to_unsigned(MODE_BYTE, 8)));
        for i in 0 to 4 loop uart_send(K1(i)); end loop;
        wait for 250 * CPB * CLK_PERIOD;
        assert led(3) = '1' report "timeout non signale (LED3)" severity failure;
        assert led(0) = '1' report "retour a l'etat pret attendu apres timeout" severity failure;
        s0 := got_cnt; send_frame(K2, IV2, PTL(0 to 15));
        expect("apres timeout", CTL(0 to 15), s0);

        -- 5. longueur nulle : trame abandonnee, puis reprise normale
        uart_send(x"A5"); uart_send(std_logic_vector(to_unsigned(MODE_BYTE, 8)));
        for i in K1'range  loop uart_send(K1(i));  end loop;
        for i in IV1'range loop uart_send(IV1(i)); end loop;
        uart_send(x"00"); uart_send(x"00");
        wait for 32 * CPB * CLK_PERIOD;
        s0 := got_cnt; send_frame(K1, IV1, ZERO8);
        expect("apres longueur nulle", EXP1, s0);

        -- bilan : aucun octet en trop, aucune erreur RX (overrun / stop bit)
        wait for 125 * CPB * CLK_PERIOD;
        assert got_cnt = s0 + 8 report "octets de sortie en trop" severity failure;
        assert led(2) = '0' report "erreur RX signalee (LED2)" severity failure;

        -- 6. code MODE invalide : trame rejetee, LED2 allumee, puis reprise normale
        uart_send(x"A5"); uart_send(x"07");
        wait for 13 * CPB * CLK_PERIOD;
        assert led(2) = '1' report "mode invalide non signale (LED2)" severity failure;
        assert led(0) = '1' report "retour a S_SYNC attendu apres mode invalide" severity failure;
        s0 := got_cnt; send_frame(K1, IV1, ZERO8);
        expect("apres mode invalide", EXP1, s0);
        report "TEST PASSED";
        std.env.stop;
    end process;
end architecture;
