library IEEE; use IEEE.STD_LOGIC_1164.ALL; use IEEE.NUMERIC_STD.ALL;
-- Mesure du debit interne de Trivium_Dynamic_Core : source et puits toujours prets.
entity Dynamic_Core_throughput_tb is generic ( FACTOR : integer := 8; NBYTES : integer := 1000 ); end entity;
architecture sim of Dynamic_Core_throughput_tb is
  signal clk : std_logic := '0'; signal rst : std_logic := '1';
  signal cfg_valid, cfg_ready, din_valid, din_ready, din_last, dout_valid, dout_last : std_logic := '0';
  signal cfg_data, din_data, dout_data : std_logic_vector(7 downto 0) := (others => '0');
  signal sent : integer := 0;
begin
  clk <= not clk after 5 ns;
  dut : entity work.Trivium_Dynamic_Core port map (clk, rst, '0', std_logic_vector(to_unsigned(FACTOR,8)),
        cfg_valid, cfg_ready, cfg_data, din_valid, din_ready, din_data, din_last, dout_valid, '1', dout_data, dout_last);
  process
    variable t0 : time; variable n : integer := 0;
  begin
    wait for 20 ns; rst <= '0';
    cfg_valid <= '1';
    for i in 0 to 19 loop wait until rising_edge(clk) and cfg_ready = '1'; end loop;
    cfg_valid <= '0';
    din_valid <= '1';
    wait until rising_edge(clk) and din_ready = '1'; t0 := now; n := 1;
    while n < NBYTES loop
      if n = NBYTES-1 then din_last <= '1'; end if;
      wait until rising_edge(clk) and din_ready = '1'; n := n + 1;
    end loop;
    report "FACTOR=" & integer'image(FACTOR) & " cycles/octet x1000 = "
      & integer'image(((now - t0) / 10 ns) * 1000 / (NBYTES-1));
    std.env.stop;
  end process;
end architecture;
