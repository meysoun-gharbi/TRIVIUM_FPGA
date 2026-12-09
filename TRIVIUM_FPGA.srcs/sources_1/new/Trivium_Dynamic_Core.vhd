-- =============================================================================
-- Trivium_Dynamic_Core.vhd : coeur de chiffrement Trivium
-- =============================================================================
--
-- ROLE
--   Recoit (octet par octet) la cle et l'IV, effectue l'initialisation de
--   Trivium (1152 rounds), puis chiffre chaque octet du message :
--        octet chiffre = octet clair XOR octet de keystream
--   Comme le chiffrement par flot est symetrique, le meme circuit dechiffre.
--
-- FACTEUR DE PARALLELISATION (choisi a l'execution par factor_in)
--   C'est le nombre de rounds de Trivium calcules en un seul cycle
--   d'horloge : 1, 8, 16, 32 ou 64. Plus il est grand, moins il faut de
--   cycles pour l'initialisation et pour produire le keystream.
--   La logique pour 64 rounds est toujours presente dans le circuit ; le
--   facteur choisit seulement combien de ces rounds sont utilises.
--
-- DEROULEMENT (machine a etats)
--   LOAD   : reception des 20 octets de configuration (10 cle + 10 IV),
--            rangement direct dans l'etat interne de 288 bits.
--   WARMUP : 1152 rounds d'initialisation, F rounds par cycle.
--   RUN    : generation du keystream et chiffrement octet par octet.
--   FINISH : attente de l'envoi du dernier octet chiffre, puis retour LOAD.
--
-- INTERFACES (toutes avec poignee de main valid/ready : un octet passe au
-- front d'horloge ou valid = '1' et ready = '1'). Grace a elles, le coeur
-- supporte une arrivee progressive de la cle et de l'IV, et des pauses dans
-- le flux de donnees, en entree comme en sortie.
--   cfg_*  : octets de cle et d'IV (entree)
--   din_*  : octets du message en clair (entree)
--   dout_* : octets chiffres (sortie)
-- =============================================================================

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity Trivium_Dynamic_Core is
    generic (
        -- Convention d'ordre des bits. true = celle des vecteurs de test
        -- officiels eSTREAM (valeur utilisee dans tout le projet).
        ESTREAM_CONV : boolean := true
    );
    port (
        clk       : in  std_logic;                     -- horloge 100 MHz
        rst       : in  std_logic;                     -- reset general (bouton)
        restart   : in  std_logic;                     -- remise a zero demandee par le Wrapper
                                                       -- (trame abandonnee)
        factor_in : in  std_logic_vector(7 downto 0);  -- code du facteur : 01, 08, 10, 20, 40

        -- Configuration : 20 octets, d'abord les 10 de la cle, puis les 10 de l'IV
        cfg_valid : in  std_logic;                     -- '1' : un octet de config est presente
        cfg_ready : out std_logic;                     -- '1' : le coeur peut l'accepter
        cfg_data  : in  std_logic_vector(7 downto 0);  -- l'octet de config

        -- Message en clair
        din_valid : in  std_logic;                     -- '1' : un octet clair est presente
        din_ready : out std_logic;                     -- '1' : le coeur peut le chiffrer
        din_data  : in  std_logic_vector(7 downto 0);  -- l'octet clair
        din_last  : in  std_logic;                     -- '1' : dernier octet du message

        -- Message chiffre
        dout_valid : out std_logic;                    -- '1' : un octet chiffre est disponible
        dout_ready : in  std_logic;                    -- '1' : le destinataire (emetteur UART) le prend
        dout_data  : out std_logic_vector(7 downto 0); -- l'octet chiffre
        dout_last  : out std_logic                     -- '1' : dernier octet chiffre
    );
end entity Trivium_Dynamic_Core;

architecture RTL of Trivium_Dynamic_Core is

    -- Nombre de rounds d'initialisation imposes par Trivium (4 x 288).
    constant WARMUP_ROUNDS : integer := 1152;

    -- Types :
    --   state_vector_t     : etat interne de Trivium, 288 bits
    --   keystream_vector_t : jusqu'a 64 bits de keystream (cas x64)
    subtype state_vector_t is std_logic_vector(287 downto 0);
    subtype keystream_vector_t is std_logic_vector(63 downto 0);

    -- Etat "vide" de Trivium : tous les bits a 0 sauf les 3 derniers
    -- (285, 286, 287) a 1, comme le demande la specification. La cle et l'IV
    -- seront ecrits par-dessus pendant LOAD.
    constant INIT_PATTERN : state_vector_t :=
        (287 downto 285 => '1', others => '0');

    -- Etats de la machine (voir l'en-tete du fichier).
    type state_t is (LOAD, WARMUP, RUN, FINISH);
    signal state : state_t := LOAD;

    -- Etat interne de Trivium (288 bits). Il regroupe les trois registres a
    -- decalage de l'algorithme (indices a partir de 0) :
    --   registre 1 : bits   0 a  92 (93 bits)  - recoit la cle
    --   registre 2 : bits  93 a 176 (84 bits)  - recoit l'IV
    --   registre 3 : bits 177 a 287 (111 bits)
    signal s : state_vector_t := INIT_PATTERN;

    -- Facteur reellement utilise (1, 8, 16, 32 ou 64), decode depuis factor_in.
    signal active_factor : integer range 1 to 64 := 8;

    -- Numero de l'octet de configuration attendu (0-9 = cle, 10-19 = IV).
    signal cfg_count : integer range 0 to 19 := 0;

    -- Nombre de rounds d'initialisation deja effectues (0 a 1152).
    signal warmup_done : integer range 0 to WARMUP_ROUNDS := 0;

    -- Tampon de keystream. Les bits generes sont ajoutes a la suite des bits
    -- non encore utilises ; l'octet de keystream a utiliser est toujours
    -- ks_buffer(7 downto 0).
    -- ks_count = nombre de bits valides dans ce tampon (0 a 64).
    signal ks_buffer : keystream_vector_t := (others => '0');
    signal ks_count : integer range 0 to 64 := 0;

    -- Registres de sortie (octet chiffre en attente d'etre pris par
    -- l'emetteur UART).
    signal dout_valid_r : std_logic := '0';
    signal dout_data_r  : std_logic_vector(7 downto 0) := (others => '0');
    signal dout_last_r  : std_logic := '0';

    -- Copie interne de din_ready (une sortie ne peut pas etre relue en VHDL).
    signal din_ready_i : std_logic;

    -- -------------------------------------------------------------------------
    -- Procedure step_dynamic : calcule "factor" rounds de Trivium a la suite.
    --   s_in   : etat de depart
    --   factor : nombre de rounds a calculer (1 a 64)
    --   s_out  : etat apres ces rounds
    --   ks_out : bits de keystream produits (ks_out(i) = bit du round i)
    -- Tout est fait dans un seul cycle d'horloge : la boucle "for" ne
    -- represente pas un deroulement dans le temps, elle decrit 64 copies du
    -- circuit d'un round, branchees les unes a la suite des autres. La
    -- condition "i < factor" choisit combien de ces copies sont utilisees.
    -- -------------------------------------------------------------------------
    procedure step_dynamic (
        constant s_in : in state_vector_t;
        constant factor : in integer;
        variable s_out : out state_vector_t;
        variable ks_out : out keystream_vector_t
    ) is
        variable v : state_vector_t;         -- etat courant pendant le calcul
        variable t1, t2, t3 : std_logic;     -- valeurs intermediaires d'un round
        variable z : std_logic;              -- bit de keystream du round
    begin

        v := s_in;
        ks_out := (others => '0');

        for i in 0 to 63 loop

            if i < factor then

                -- Un round de Trivium (indices a partir de 0) :
                -- 1) somme de deux bits de chaque registre
                t1 := v(65) xor v(92);
                t2 := v(161) xor v(176);
                t3 := v(242) xor v(287);

                -- 2) bit de keystream produit par ce round
                z := t1 xor t2 xor t3;

                -- 3) bits de retroaction : on ajoute un terme non lineaire
                --    (AND de deux bits voisins) et un bit d'un autre registre
                t1 := t1 xor (v(90) and v(91)) xor v(170);
                t2 := t2 xor (v(174) and v(175)) xor v(263);
                t3 := t3 xor (v(285) and v(286)) xor v(68);

                -- 4) mise a jour de l'etat : chaque registre se decale d'une
                --    position, son dernier bit sort, et il recoit en premiere
                --    position le bit de retroaction de son voisin :
                --      registre 3 : t2 entre en position 177
                --      registre 2 : t1 entre en position 93
                --      registre 1 : t3 entre en position 0
                v := v(286 downto 177) & t2 &
                     v(175 downto 93) & t1 &
                     v(91 downto 0) & t3;

                -- 5) rangement du bit de keystream. Avec ESTREAM_CONV, le
                --    bit du round i va a l'indice i ; sinon l'ordre des bits
                --    est inverse a l'interieur de chaque octet.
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

    -- -------------------------------------------------------------------------
    -- Signaux ready / valid (logique combinatoire)
    -- -------------------------------------------------------------------------

    -- Le coeur accepte de la configuration uniquement dans LOAD, hors reset.
    cfg_ready <= '1'
        when state = LOAD and rst = '0' and restart = '0'
        else '0';

    -- Le coeur accepte un octet clair si :
    --   - il est en RUN (initialisation terminee),
    --   - il a au moins 8 bits de keystream d'avance (un octet complet),
    --   - son registre de sortie est libre, ou se libere a ce cycle
    --     (l'emetteur prend l'octet precedent : dout_ready = '1'),
    --   - il n'est pas en reset.
    -- Sinon din_ready = '0' et le Wrapper attend : c'est ce qui absorbe les
    -- pauses (initialisation en cours, emetteur UART occupe...).
    din_ready_i <= '1'
        when state = RUN
         and ks_count >= 8
         and (dout_valid_r = '0' or dout_ready = '1')
         and rst = '0'
         and restart = '0'
        else '0';

    din_ready <= din_ready_i;

    -- Pas d'octet chiffre presente pendant un reset.
    dout_valid <= dout_valid_r
        when rst = '0' and restart = '0'
        else '0';

    dout_data <= dout_data_r;
    dout_last <= dout_last_r;

    -- -------------------------------------------------------------------------
    -- Processus principal (synchrone)
    -- -------------------------------------------------------------------------
    main_process : process(clk)

        -- Variables de travail (valeurs intermediaires dans un meme cycle) :
        --   v_s            : copie de l'etat pendant l'ecriture d'un octet de config
        --   v_next, v_ks   : resultats de step_dynamic (nouvel etat, keystream)
        --   v_buffer       : copie du tampon de keystream pendant sa mise a jour
        --   pos            : position de bit calculee
        --   decoded_factor : facteur decode depuis factor_in
        variable v_s : state_vector_t;
        variable v_next : state_vector_t;
        variable v_ks : keystream_vector_t;
        variable v_buffer : keystream_vector_t;

        variable pos : integer;
        variable decoded_factor : integer range 1 to 64;

    begin

        if rising_edge(clk) then

            if rst = '1' or restart = '1' then

                -- Remise a zero complete : retour en LOAD, etat interne et
                -- tampon effaces (la cle ne reste pas dans le circuit).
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

                -- Si l'emetteur UART prend l'octet chiffre a ce front, le
                -- registre de sortie se libere. (Un nouvel octet peut etre
                -- ecrit dans le meme cycle plus bas, dans RUN : cette
                -- affectation-la l'emporte car elle vient apres.)
                if dout_valid_r = '1' and dout_ready = '1' then
                    dout_valid_r <= '0';
                    dout_data_r <= (others => '0');
                    dout_last_r <= '0';
                end if;

                case state is

                    -- =========================================================
                    -- LOAD : reception de la cle et de l'IV, octet par octet.
                    -- Chaque octet est ecrit dans l'etat des son arrivee : la
                    -- configuration peut donc arriver progressivement, avec
                    -- des pauses entre les octets (cfg_valid = '0' : on attend).
                    -- =========================================================
                    when LOAD =>

                        if cfg_valid = '1' then

                            -- Au premier octet, on lit le facteur choisi et on
                            -- repart d'un tampon de keystream vide.
                            if cfg_count = 0 then

                                case factor_in is

                                    when x"01" => decoded_factor := 1;
                                    when x"08" => decoded_factor := 8;
                                    when x"10" => decoded_factor := 16;
                                    when x"20" => decoded_factor := 32;
                                    when x"40" => decoded_factor := 64;

                                    -- Code inconnu : x8 par defaut (le
                                    -- Wrapper filtre deja les codes invalides).
                                    when others => decoded_factor := 8;

                                end case;

                                active_factor <= decoded_factor;

                                warmup_done <= 0;
                                ks_buffer <= (others => '0');
                                ks_count <= 0;

                            end if;

                            v_s := s;

                            -- Calcul de la position de l'octet dans l'etat.
                            -- Octets 0 a 9 (cle) : dans le registre 1 (bits 0-79).
                            -- Octets 10 a 19 (IV) : dans le registre 2
                            -- (bits 93-172, d'ou le "93 +").
                            -- Avec ESTREAM_CONV, le 1er octet envoye va aux
                            -- positions les plus hautes (72-79 pour la cle) :
                            -- c'est l'ordre qui reproduit les vecteurs eSTREAM.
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

                            -- Ecriture des 8 bits de l'octet a partir de pos,
                            -- en commencant par son bit de poids fort (bit 7).
                            for j in 0 to 7 loop
                                v_s(pos + j) := cfg_data(7 - j);
                            end loop;

                            s <= v_s;

                            if cfg_count = 19 then

                                -- Les 20 octets sont arrives : on lance
                                -- l'initialisation.
                                cfg_count <= 0;
                                warmup_done <= 0;
                                state <= WARMUP;

                            else

                                cfg_count <= cfg_count + 1;

                            end if;

                        end if;

                    -- =========================================================
                    -- WARMUP : 1152 rounds d'initialisation, active_factor
                    -- rounds par cycle, donc 1152 / F cycles
                    -- (1152 cycles en x1 ... 18 cycles en x64).
                    -- Les bits de keystream produits ici sont ignores (v_ks
                    -- n'est pas utilise) : c'est la regle de Trivium.
                    -- =========================================================
                    when WARMUP =>

                        step_dynamic(s, active_factor, v_next, v_ks);

                        s <= v_next;

                        if warmup_done + active_factor >= WARMUP_ROUNDS then

                            warmup_done <= WARMUP_ROUNDS;
                            state <= RUN;

                        else

                            warmup_done <= warmup_done + active_factor;

                        end if;

                    -- =========================================================
                    -- RUN : a chaque cycle, le coeur fait UNE de ces deux
                    -- actions :
                    --   a) s'il a moins de 8 bits de keystream d'avance, il
                    --      calcule F nouveaux bits et les ajoute au tampon ;
                    --   b) sinon, si un octet clair est disponible et la sortie
                    --      libre, il le chiffre avec les 8 premiers bits du
                    --      tampon.
                    -- Si aucun octet clair n'arrive (pause du PC), le coeur
                    -- reste simplement en attente avec son keystream pret.
                    -- =========================================================
                    when RUN =>

                        if ks_count < 8 then

                            -- a) Generation de F bits de keystream.
                            step_dynamic(s, active_factor, v_next, v_ks);

                            s <= v_next;

                            -- On ajoute les nouveaux bits juste apres les
                            -- ks_count bits deja presents dans le tampon.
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
                            -- Les facteurs valent 1 ou un multiple de 8 :
                            -- ks_count ne depasse donc jamais 64.

                        elsif din_valid = '1' and din_ready_i = '1' then

                            -- b) Chiffrement d'un octet :
                            --    chiffre = clair XOR 8 premiers bits du keystream.
                            dout_data_r <= din_data xor ks_buffer(7 downto 0);
                            dout_valid_r <= '1';
                            dout_last_r <= din_last;

                            if din_last = '1' then

                                -- Dernier octet du message : on efface
                                -- immediatement l'etat et le keystream (la cle
                                -- ne doit pas rester dans le circuit), puis on
                                -- attend que l'octet chiffre soit envoye.
                                s <= INIT_PATTERN;
                                ks_buffer <= (others => '0');
                                ks_count <= 0;

                                state <= FINISH;

                            else

                                -- On retire l'octet utilise : decalage du
                                -- tampon de 8 bits vers la droite, les bits
                                -- suivants arrivent en ks_buffer(7 downto 0).
                                ks_buffer <= std_logic_vector(
                                    shift_right(unsigned(ks_buffer), 8)
                                );

                                ks_count <= ks_count - 8;

                            end if;

                        end if;

                    -- =========================================================
                    -- FINISH : attente que l'emetteur UART prenne le dernier
                    -- octet chiffre, puis retour en LOAD pour une nouvelle
                    -- trame (nouvelle cle, nouvel IV).
                    -- =========================================================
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
