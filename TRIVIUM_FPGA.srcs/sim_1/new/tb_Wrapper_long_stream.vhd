library IEEE; use IEEE.STD_LOGIC_1164.ALL; use IEEE.NUMERIC_STD.ALL;
-- Flux continu de N octets envoyes dos a dos par un "PC" (BIT_PS = duree d un bit en ps ;
-- 8680556 = 115200 bauds exacts, 8666667 = 115384 bauds, debit reel d un convertisseur FTDI regle sur 115200),
-- carte a 100 MHz (868 cycles/bit). On surveille LED2 (erreur RX / debordement).
entity Wrapper_long_stream_tb is generic ( N : integer := 20000; BIT_PS : integer := 8680556 ); end entity;
architecture sim of Wrapper_long_stream_tb is
  signal clk : std_logic := '0'; signal rst : std_logic := '1';
  signal rx_line : std_logic := '1'; signal tx_line : std_logic; signal led : std_logic_vector(3 downto 0);
  signal got : integer := 0;
  constant BIT_T : time := BIT_PS * 1 ps;
begin
  clk <= not clk after 5 ns;
  dut : entity work.Trivium_UART_Wrapper port map (clk, rst, rx_line, tx_line, led);
  mon : process begin
    wait until tx_line = '0'; wait for BIT_T * 9.5; got <= got + 1;
  end process;
  process
    procedure snd(b : std_logic_vector(7 downto 0)) is begin
      rx_line <= '0'; wait for BIT_T;
      for i in 0 to 7 loop rx_line <= b(i); wait for BIT_T; end loop;
      rx_line <= '1'; wait for BIT_T;
    end procedure;
    variable n16 : std_logic_vector(15 downto 0) := std_logic_vector(to_unsigned(N,16));
  begin
    wait for 200 ns; rst <= '0'; wait for 200 ns;
    snd(x"A5"); snd(x"40");
    for i in 0 to 19 loop snd(x"00"); end loop;
    snd(n16(15 downto 8)); snd(n16(7 downto 0));
    for i in 0 to N-1 loop
      snd(std_logic_vector(to_unsigned(i mod 256, 8)));
      if led(2) = '1' then
        report "DEBORDEMENT RX apres " & integer'image(i+1) & " octets de donnees"; std.env.stop;
      end if;
    end loop;
    wait for BIT_T * 40;
    report "AUCUN debordement sur " & integer'image(N) & " octets, " & integer'image(got) & " octets renvoyes";
    std.env.stop;
  end process;
end architecture;
