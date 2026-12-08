-- ═════════════ DOMINÓ ONLINE · Héctor Apunta Domino RD ═════════════
-- Proyecto de Supabase propio del dominó (separado del gimnasio).
-- Seguridad: las tablas están cerradas (RLS sin políticas y sin permisos para anon/authenticated).
-- Todo pasa por funciones del servidor que validan turno, ficha y reglas. Cada jugador solo recibe SUS fichas.
-- Identidad: cada celular genera un código secreto al azar; aquí solo se guarda su huella (sha256). No hay cuentas.

create extension if not exists pgcrypto with schema extensions;

-- ───────────── tablas ─────────────
create table if not exists public.salas (
  codigo text primary key,
  modo text not null check (modo in ('parejas', 'cara_a_cara')),
  meta int not null default 200 check (meta in (100, 150, 200)),
  pase boolean not null default true,
  capicua boolean not null default true,
  estado text not null default 'esperando' check (estado in ('esperando', 'jugando', 'mano_terminada', 'terminada')),
  tablero jsonb not null default '[]'::jsonb,     -- [[a,b],...] ya orientadas, de izquierda a derecha
  izq int, der int,
  turno int not null default 0,
  mano_num int not null default 0,
  pases int not null default 0,
  ultimo int,                                      -- asiento que puso la última ficha
  centro int not null default 0,                   -- posición (en tablero) de la primera ficha puesta: sirve para dibujar la mesa igual en todos los celulares
  salida jsonb,                                    -- ficha con la que se debe salir (primera mano de la partida)
  puntos jsonb not null default '{"p1":0,"p2":0}'::jsonb,
  zapateras jsonb not null default '{"p1":0,"p2":0}'::jsonb,
  ganadas jsonb not null default '{"p1":0,"p2":0}'::jsonb,
  resumen jsonb,
  evento text,
  version int not null default 0,
  creada timestamptz not null default now(),
  actualizada timestamptz not null default now()
);
create table if not exists public.jugadores (
  codigo text not null references public.salas (codigo) on delete cascade,
  asiento int not null check (asiento between 0 and 3),
  nombre text not null,
  token_hash text not null,
  primary key (codigo, asiento),
  unique (codigo, token_hash)
);
create table if not exists public.manos (
  codigo text not null,
  asiento int not null,
  fichas jsonb not null,
  primary key (codigo, asiento),
  foreign key (codigo, asiento) references public.jugadores (codigo, asiento) on delete cascade
);
create table if not exists public.intentos (clave text not null, momento timestamptz not null default now());
create index if not exists intentos_clave_momento on public.intentos (clave, momento);
create index if not exists salas_actualizada on public.salas (actualizada);

alter table public.salas add column if not exists centro int not null default 0;

alter table public.salas enable row level security;
alter table public.jugadores enable row level security;
alter table public.manos enable row level security;
alter table public.intentos enable row level security;
revoke all on public.salas, public.jugadores, public.manos, public.intentos from public, anon, authenticated;

-- ───────────── ayudas internas (nadie de afuera puede llamarlas) ─────────────
create or replace function public._dom_n(p_modo text) returns int language sql immutable as $$
  select case when p_modo = 'parejas' then 4 else 2 end $$;
create or replace function public._dom_eq(p_modo text, p_asiento int) returns int language sql immutable as $$
  select case when p_modo = 'parejas' then p_asiento % 2 else p_asiento end $$;
create or replace function public._dom_suma(p jsonb) returns int language sql immutable as $$
  select coalesce(sum((f ->> 0)::int + (f ->> 1)::int), 0)::int from jsonb_array_elements(p) as t(f) $$;
create or replace function public._dom_hash(p_token text) returns text language sql immutable set search_path = public, extensions as $$
  select encode(extensions.digest(p_token, 'sha256'), 'hex') $$;
create or replace function public._dom_golpe(p_clave text, p_max int) returns boolean language plpgsql as $$
begin
  if (select count(*) from public.intentos where clave = p_clave and momento > now() - interval '1 hour') >= p_max then return false; end if;
  insert into public.intentos (clave) values (p_clave);
  return true;
end $$;
create or replace function public._dom_nombre(p_codigo text, p_asiento int) returns text language sql stable as $$
  select nombre from public.jugadores where codigo = p_codigo and asiento = p_asiento $$;

-- reparte 7 fichas a cada jugador y decide quién sale
create or replace function public._dom_repartir(p_codigo text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  s public.salas%rowtype; v_n int; v_mazo jsonb; v_i int; v_mano jsonb; v_sale int; v_salida jsonb;
begin
  select * into s from public.salas where codigo = p_codigo for update;
  v_n := public._dom_n(s.modo);
  select jsonb_agg(jsonb_build_array(a, b) order by random()) into v_mazo
    from (select a, b from generate_series(0, 6) a, generate_series(0, 6) b where b >= a) t;
  delete from public.manos where codigo = p_codigo;
  for v_i in 0 .. v_n - 1 loop
    select jsonb_agg(m.f order by m.ord) into v_mano
      from (select f, ord from jsonb_array_elements(v_mazo) with ordinality as t(f, ord)
             where ord > v_i * 7 and ord <= (v_i + 1) * 7) m;
    insert into public.manos (codigo, asiento, fichas) values (p_codigo, v_i, v_mano);
  end loop;
  if s.mano_num = 0 then      -- primera mano de la partida: sale el doble más alto (el 6-6 en parejas)
    select m.asiento, t.f into v_sale, v_salida
      from public.manos m, jsonb_array_elements(m.fichas) as t(f)
     where m.codigo = p_codigo
     order by ((t.f ->> 0)::int = (t.f ->> 1)::int) desc, (t.f ->> 0)::int + (t.f ->> 1)::int desc, greatest((t.f ->> 0)::int, (t.f ->> 1)::int) desc
     limit 1;
  else
    v_sale := coalesce((s.resumen ->> 'siguiente_sale')::int, 0); v_salida := null;
  end if;
  update public.salas set estado = 'jugando', tablero = '[]'::jsonb, izq = null, der = null, centro = 0, turno = v_sale, pases = 0,
         ultimo = null, mano_num = mano_num + 1, salida = v_salida, resumen = null,
         evento = format('Mano %s: sale %s', mano_num + 1, public._dom_nombre(p_codigo, v_sale)),
         version = version + 1, actualizada = now()
   where codigo = p_codigo;
end $$;

-- cierra la mano (pegó o trancaron): suma puntos, revela las fichas y revisa si alguien llegó a la meta
create or replace function public._dom_cerrar(p_codigo text, p_tipo text, p_eq int, p_pts int, p_sale int, p_capi boolean, p_texto text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  s public.salas%rowtype; v_pu jsonb; v_k text; v_manos jsonb; v_res jsonb; v_g int; v_zap boolean := false; v_estado text := 'mano_terminada';
begin
  select * into s from public.salas where codigo = p_codigo;
  v_pu := s.puntos;
  if p_eq is not null and p_pts > 0 then
    v_k := 'p' || (p_eq + 1);
    v_pu := jsonb_set(v_pu, array[v_k], to_jsonb((v_pu ->> v_k)::int + p_pts));
  end if;
  select jsonb_object_agg(asiento::text, fichas) into v_manos from public.manos where codigo = p_codigo;
  v_res := jsonb_build_object('tipo', p_tipo, 'equipo', case when p_eq is null then null else 'p' || (p_eq + 1) end,
                              'puntos', p_pts, 'capicua', p_capi, 'siguiente_sale', p_sale, 'manos', v_manos, 'texto', p_texto);
  if (v_pu ->> 'p1')::int >= s.meta or (v_pu ->> 'p2')::int >= s.meta then
    v_g := case when (v_pu ->> 'p1')::int >= s.meta and (v_pu ->> 'p1')::int >= (v_pu ->> 'p2')::int then 0 else 1 end;
    v_estado := 'terminada';
    v_zap := ((v_pu ->> ('p' || (2 - v_g)))::int = 0);
    v_res := v_res || jsonb_build_object('partida', jsonb_build_object('ganador', 'p' || (v_g + 1), 'zapatera', v_zap));
    update public.salas set
      ganadas = jsonb_set(ganadas, array['p' || (v_g + 1)], to_jsonb((ganadas ->> ('p' || (v_g + 1)))::int + 1)),
      zapateras = case when v_zap then jsonb_set(zapateras, array['p' || (v_g + 1)], to_jsonb((zapateras ->> ('p' || (v_g + 1)))::int + 1)) else zapateras end
     where codigo = p_codigo;
  end if;
  update public.salas set puntos = v_pu, estado = v_estado, resumen = v_res, evento = p_texto, version = version + 1, actualizada = now()
   where codigo = p_codigo;
end $$;

-- ───────────── funciones públicas (las únicas que usa la app) ─────────────
create or replace function public.dom_crear(p_token text, p_nombre text, p_modo text default 'parejas', p_meta int default 200,
                                            p_pase boolean default true, p_capicua boolean default true) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_h text; v_nombre text; v_cod text; v_try int := 0; v_alfa constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
begin
  if p_token is null or length(p_token) < 24 or length(p_token) > 128 then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  if p_modo is null or p_modo not in ('parejas', 'cara_a_cara') then return jsonb_build_object('ok', false, 'error', 'modo'); end if;
  if p_meta is null or p_meta not in (100, 150, 200) then return jsonb_build_object('ok', false, 'error', 'meta'); end if;
  v_h := public._dom_hash(p_token);
  v_nombre := left(btrim(regexp_replace(coalesce(p_nombre, ''), '\s+', ' ', 'g')), 20);
  if v_nombre = '' then v_nombre := 'Jugador 1'; end if;
  delete from public.intentos where momento < now() - interval '1 day';
  delete from public.salas where actualizada < now() - interval '1 day';
  if not public._dom_golpe('crear:' || v_h, 10) or not public._dom_golpe('crear', 200) then
    return jsonb_build_object('ok', false, 'error', 'limite');
  end if;
  loop
    v_cod := 'RD-' || (select string_agg(substr(v_alfa, 1 + floor(random() * 32)::int, 1), '') from generate_series(1, 4));
    exit when not exists (select 1 from public.salas where codigo = v_cod);
    v_try := v_try + 1;
    if v_try > 20 then return jsonb_build_object('ok', false, 'error', 'limite'); end if;
  end loop;
  insert into public.salas (codigo, modo, meta, pase, capicua, evento, version)
    values (v_cod, p_modo, p_meta, coalesce(p_pase, true), coalesce(p_capicua, true), v_nombre || ' creó la mesa', 1);
  insert into public.jugadores (codigo, asiento, nombre, token_hash) values (v_cod, 0, v_nombre, v_h);
  return jsonb_build_object('ok', true, 'codigo', v_cod, 'asiento', 0);
end $$;

create or replace function public.dom_unirse(p_token text, p_nombre text, p_codigo text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_h text; v_cod text; v_nombre text; s public.salas%rowtype; v_seat int; v_n int; v_cuantos int;
begin
  if p_token is null or length(p_token) < 24 or length(p_token) > 128 then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  v_h := public._dom_hash(p_token);
  v_cod := upper(btrim(coalesce(p_codigo, '')));
  if length(v_cod) > 12 then return jsonb_build_object('ok', false, 'error', 'no_existe'); end if;
  if v_cod !~ '^RD-' then v_cod := 'RD-' || v_cod; end if;
  if (select count(*) from public.intentos where clave = 'fallo:' || v_h and momento > now() - interval '1 hour') >= 20
     or (select count(*) from public.intentos where clave = 'fallo' and momento > now() - interval '1 hour') >= 300 then
    return jsonb_build_object('ok', false, 'error', 'limite');
  end if;
  select * into s from public.salas where codigo = v_cod for update;
  if not found then
    insert into public.intentos (clave) values ('fallo:' || v_h), ('fallo');
    return jsonb_build_object('ok', false, 'error', 'no_existe');
  end if;
  select asiento into v_seat from public.jugadores where codigo = v_cod and token_hash = v_h;
  if v_seat is not null then return jsonb_build_object('ok', true, 'codigo', v_cod, 'asiento', v_seat); end if;   -- volvió a entrar
  if s.estado <> 'esperando' then return jsonb_build_object('ok', false, 'error', 'en_juego'); end if;
  v_n := public._dom_n(s.modo);
  select count(*) into v_cuantos from public.jugadores where codigo = v_cod;
  if v_cuantos >= v_n then return jsonb_build_object('ok', false, 'error', 'llena'); end if;
  select min(g) into v_seat from generate_series(0, v_n - 1) g
   where not exists (select 1 from public.jugadores j where j.codigo = v_cod and j.asiento = g);
  v_nombre := left(btrim(regexp_replace(coalesce(p_nombre, ''), '\s+', ' ', 'g')), 20);
  if v_nombre = '' then v_nombre := 'Jugador ' || (v_seat + 1); end if;
  insert into public.jugadores (codigo, asiento, nombre, token_hash) values (v_cod, v_seat, v_nombre, v_h);
  if v_cuantos + 1 = v_n then
    perform public._dom_repartir(v_cod);
  else
    update public.salas set evento = v_nombre || ' se sentó (' || (v_cuantos + 1) || ' de ' || v_n || ')', version = version + 1, actualizada = now() where codigo = v_cod;
  end if;
  return jsonb_build_object('ok', true, 'codigo', v_cod, 'asiento', v_seat);
end $$;

create or replace function public.dom_estado(p_token text, p_codigo text, p_version int default -1) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_cod text := upper(btrim(coalesce(p_codigo, ''))); s public.salas%rowtype; v_seat int;
begin
  if p_token is null or length(p_token) < 24 or length(p_token) > 128 then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  select * into s from public.salas where codigo = v_cod;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  select asiento into v_seat from public.jugadores where codigo = v_cod and token_hash = public._dom_hash(p_token);
  if v_seat is null then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  if p_version is not null and p_version = s.version then return jsonb_build_object('ok', true, 'igual', true, 'version', s.version); end if;
  return jsonb_build_object(
    'ok', true, 'igual', false, 'version', s.version, 'codigo', s.codigo, 'modo', s.modo, 'meta', s.meta, 'pase', s.pase, 'capicua', s.capicua,
    'estado', s.estado, 'tablero', s.tablero, 'centro', s.centro, 'izq', s.izq, 'der', s.der, 'turno', s.turno, 'mano_num', s.mano_num, 'pases', s.pases,
    'puntos', s.puntos, 'zapateras', s.zapateras, 'ganadas', s.ganadas, 'evento', s.evento, 'salida', s.salida,
    'yo', v_seat, 'n', public._dom_n(s.modo),
    'jugadores', (select coalesce(jsonb_agg(jsonb_build_object('asiento', j.asiento, 'nombre', j.nombre,
                                  'fichas', coalesce(jsonb_array_length(m.fichas), 0)) order by j.asiento), '[]'::jsonb)
                    from public.jugadores j left join public.manos m on m.codigo = j.codigo and m.asiento = j.asiento
                   where j.codigo = v_cod),
    'mi_mano', coalesce((select fichas from public.manos where codigo = v_cod and asiento = v_seat), '[]'::jsonb),
    'resumen', case when s.estado in ('mano_terminada', 'terminada') then s.resumen else null end);
end $$;

create or replace function public.dom_jugar(p_token text, p_codigo text, p_a int, p_b int, p_lado text default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_cod text := upper(btrim(coalesce(p_codigo, ''))); s public.salas%rowtype; v_seat int; v_n int; v_mano jsonb; v_idx int; v_f jsonb;
  v_fa int; v_fb int; v_izq int; v_der int; v_fd boolean; v_fi boolean; v_der_lado boolean; v_nuevo jsonb; v_quedan jsonb; v_tab jsonb;
  v_capi boolean := false; v_pts int; v_txt text; v_nom text; v_centro int := 0;
begin
  if p_token is null or length(p_token) < 24 or length(p_token) > 128 then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  select * into s from public.salas where codigo = v_cod for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  select asiento, nombre into v_seat, v_nom from public.jugadores where codigo = v_cod and token_hash = public._dom_hash(p_token);
  if v_seat is null then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  if s.estado <> 'jugando' then return jsonb_build_object('ok', false, 'error', 'no_jugando'); end if;
  if s.turno <> v_seat then return jsonb_build_object('ok', false, 'error', 'no_es_tu_turno'); end if;
  if p_a is null or p_b is null or p_a not between 0 and 6 or p_b not between 0 and 6 then return jsonb_build_object('ok', false, 'error', 'ficha'); end if;
  select fichas into v_mano from public.manos where codigo = v_cod and asiento = v_seat;
  select (ord - 1)::int into v_idx from jsonb_array_elements(v_mano) with ordinality as t(f, ord)
   where ((f ->> 0)::int = p_a and (f ->> 1)::int = p_b) or ((f ->> 0)::int = p_b and (f ->> 1)::int = p_a) limit 1;
  if v_idx is null then return jsonb_build_object('ok', false, 'error', 'no_tienes_esa_ficha'); end if;
  v_f := v_mano -> v_idx; v_fa := (v_f ->> 0)::int; v_fb := (v_f ->> 1)::int; v_n := public._dom_n(s.modo);

  if jsonb_array_length(s.tablero) = 0 then
    if s.salida is not null and not ((v_fa = (s.salida ->> 0)::int and v_fb = (s.salida ->> 1)::int) or (v_fa = (s.salida ->> 1)::int and v_fb = (s.salida ->> 0)::int)) then
      return jsonb_build_object('ok', false, 'error', 'debes_salir_con_la_ficha_mayor', 'ficha', s.salida);
    end if;
    v_nuevo := jsonb_build_array(v_fa, v_fb); v_izq := v_fa; v_der := v_fb; v_tab := jsonb_build_array(v_nuevo); v_centro := 0;
  else
    v_fd := (v_fa = s.der or v_fb = s.der); v_fi := (v_fa = s.izq or v_fb = s.izq);
    if not v_fd and not v_fi then return jsonb_build_object('ok', false, 'error', 'no_encaja'); end if;
    if v_fd and v_fi and s.izq <> s.der then
      if p_lado is null or p_lado not in ('izq', 'der') then return jsonb_build_object('ok', false, 'error', 'elige_lado'); end if;
      v_der_lado := (p_lado = 'der');
    elsif p_lado = 'izq' then
      if not v_fi then return jsonb_build_object('ok', false, 'error', 'no_encaja_ese_lado'); end if; v_der_lado := false;
    elsif p_lado = 'der' then
      if not v_fd then return jsonb_build_object('ok', false, 'error', 'no_encaja_ese_lado'); end if; v_der_lado := true;
    else
      v_der_lado := v_fd;
    end if;
    v_capi := jsonb_array_length(v_mano) = 1 and v_fa <> v_fb and v_fd and v_fi and s.izq <> s.der and s.capicua;
    if v_der_lado then
      v_nuevo := case when v_fa = s.der then jsonb_build_array(v_fa, v_fb) else jsonb_build_array(v_fb, v_fa) end;
      v_tab := s.tablero || jsonb_build_array(v_nuevo); v_izq := s.izq; v_der := (v_nuevo ->> 1)::int; v_centro := s.centro;
    else
      v_nuevo := case when v_fb = s.izq then jsonb_build_array(v_fa, v_fb) else jsonb_build_array(v_fb, v_fa) end;
      v_tab := jsonb_build_array(v_nuevo) || s.tablero; v_izq := (v_nuevo ->> 0)::int; v_der := s.der; v_centro := s.centro + 1;
    end if;
  end if;

  v_quedan := v_mano - v_idx;
  update public.manos set fichas = v_quedan where codigo = v_cod and asiento = v_seat;
  update public.salas set tablero = v_tab, izq = v_izq, der = v_der, centro = v_centro, pases = 0, ultimo = v_seat where codigo = v_cod;
  v_txt := format('%s puso %s|%s', v_nom, v_nuevo ->> 0, v_nuevo ->> 1);

  if jsonb_array_length(v_quedan) = 0 then      -- pegó: su equipo se anota las fichas que quedan en las demás manos
    select coalesce(sum(public._dom_suma(fichas)), 0)::int into v_pts from public.manos where codigo = v_cod and asiento <> v_seat;
    perform public._dom_cerrar(v_cod, 'domino', public._dom_eq(s.modo, v_seat), v_pts + case when v_capi then 30 else 0 end, v_seat, v_capi,
      case when v_capi then '🔥 ¡CAPICÚA! ' else '🏆 ¡PEGÓ! ' end || v_nom || ' se anota ' || (v_pts + case when v_capi then 30 else 0 end) || ' puntos');
  else
    update public.salas set turno = (v_seat + 1) % v_n, evento = v_txt, version = version + 1, actualizada = now() where codigo = v_cod;
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.dom_pasar(p_token text, p_codigo text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_cod text := upper(btrim(coalesce(p_codigo, ''))); s public.salas%rowtype; v_seat int; v_n int; v_mano jsonb; v_pases int; v_nom text;
  v_s1 int; v_s2 int; v_eq int; v_pts int; v_pu jsonb; v_k text; v_txt text;
begin
  if p_token is null or length(p_token) < 24 or length(p_token) > 128 then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  select * into s from public.salas where codigo = v_cod for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  select asiento, nombre into v_seat, v_nom from public.jugadores where codigo = v_cod and token_hash = public._dom_hash(p_token);
  if v_seat is null then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  if s.estado <> 'jugando' then return jsonb_build_object('ok', false, 'error', 'no_jugando'); end if;
  if s.turno <> v_seat then return jsonb_build_object('ok', false, 'error', 'no_es_tu_turno'); end if;
  if jsonb_array_length(s.tablero) = 0 then return jsonb_build_object('ok', false, 'error', 'tienes_que_salir'); end if;
  select fichas into v_mano from public.manos where codigo = v_cod and asiento = v_seat;
  if exists (select 1 from jsonb_array_elements(v_mano) as t(f)
              where (f ->> 0)::int in (s.izq, s.der) or (f ->> 1)::int in (s.izq, s.der)) then
    return jsonb_build_object('ok', false, 'error', 'tienes_ficha');
  end if;
  v_n := public._dom_n(s.modo); v_pases := s.pases + 1;

  if v_pases >= v_n then      -- trancue: nadie puede jugar. Gana quien tenga menos puntos y se anota todas las fichas que quedan
    if s.modo = 'parejas' then
      select coalesce(sum(public._dom_suma(fichas)) filter (where asiento % 2 = 0), 0)::int, coalesce(sum(public._dom_suma(fichas)) filter (where asiento % 2 = 1), 0)::int
        into v_s1, v_s2 from public.manos where codigo = v_cod;
    else
      select coalesce(sum(public._dom_suma(fichas)) filter (where asiento = 0), 0)::int, coalesce(sum(public._dom_suma(fichas)) filter (where asiento = 1), 0)::int
        into v_s1, v_s2 from public.manos where codigo = v_cod;
    end if;
    v_eq := case when v_s1 < v_s2 then 0 when v_s2 < v_s1 then 1 else null end;
    v_pts := case when v_eq is null then 0 else v_s1 + v_s2 end;
    perform public._dom_cerrar(v_cod, 'trancue', v_eq, v_pts, coalesce(v_eq, s.ultimo, v_seat), false,
      case when v_eq is null then '🔒 ¡FICHA TRANCÁ! Empate: nadie se anota' else '🔒 ¡FICHA TRANCÁ! Equipo ' || (v_eq + 1) || ' gana con ' || least(v_s1, v_s2) || ' y se anota ' || v_pts end);
    return jsonb_build_object('ok', true);
  end if;

  v_txt := v_nom || ' pasó';
  if s.pase and s.modo = 'parejas' and v_pases = v_n - 1 and s.ultimo is not null then   -- los otros tres pasaron: vuelve a quien jugó
    v_eq := public._dom_eq(s.modo, s.ultimo); v_k := 'p' || (v_eq + 1);
    v_pu := jsonb_set(s.puntos, array[v_k], to_jsonb((s.puntos ->> v_k)::int + 30));
    update public.salas set puntos = v_pu where codigo = v_cod;
    v_txt := '⚡ ¡PASE CORRIDO! ' || coalesce(public._dom_nombre(v_cod, s.ultimo), '') || ' gana +30';
    if (v_pu ->> v_k)::int >= s.meta then
      perform public._dom_cerrar(v_cod, 'pase_corrido', v_eq, 0, s.ultimo, false, v_txt);
      return jsonb_build_object('ok', true);
    end if;
  end if;
  update public.salas set turno = (v_seat + 1) % v_n, pases = v_pases, evento = v_txt, version = version + 1, actualizada = now() where codigo = v_cod;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.dom_siguiente(p_token text, p_codigo text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_cod text := upper(btrim(coalesce(p_codigo, ''))); s public.salas%rowtype;
begin
  if p_token is null or length(p_token) < 24 or length(p_token) > 128 then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  select * into s from public.salas where codigo = v_cod for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  if not exists (select 1 from public.jugadores where codigo = v_cod and token_hash = public._dom_hash(p_token)) then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  if s.estado = 'jugando' then return jsonb_build_object('ok', true); end if;      -- otro jugador ya la repartió
  if s.estado <> 'mano_terminada' then return jsonb_build_object('ok', false, 'error', 'no_aplica'); end if;
  perform public._dom_repartir(v_cod);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.dom_nueva_partida(p_token text, p_codigo text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_cod text := upper(btrim(coalesce(p_codigo, ''))); s public.salas%rowtype;
begin
  if p_token is null or length(p_token) < 24 or length(p_token) > 128 then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  select * into s from public.salas where codigo = v_cod for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  if not exists (select 1 from public.jugadores where codigo = v_cod and token_hash = public._dom_hash(p_token)) then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  if s.estado = 'jugando' and s.mano_num = 1 then return jsonb_build_object('ok', true); end if;    -- otro jugador ya empezó la revancha
  if s.estado <> 'terminada' then return jsonb_build_object('ok', false, 'error', 'no_aplica'); end if;
  update public.salas set puntos = '{"p1":0,"p2":0}'::jsonb, mano_num = 0, resumen = null where codigo = v_cod;
  perform public._dom_repartir(v_cod);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.dom_salir(p_token text, p_codigo text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_cod text := upper(btrim(coalesce(p_codigo, ''))); s public.salas%rowtype; v_seat int; v_nom text;
begin
  if p_token is null or length(p_token) < 24 or length(p_token) > 128 then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  select * into s from public.salas where codigo = v_cod for update;
  if not found then return jsonb_build_object('ok', true); end if;
  select asiento, nombre into v_seat, v_nom from public.jugadores where codigo = v_cod and token_hash = public._dom_hash(p_token);
  if v_seat is null or s.estado <> 'esperando' then return jsonb_build_object('ok', true); end if;       -- ya empezó: puede volver a entrar con el mismo código
  delete from public.jugadores where codigo = v_cod and asiento = v_seat;
  if not exists (select 1 from public.jugadores where codigo = v_cod) then
    delete from public.salas where codigo = v_cod;
  else
    update public.salas set evento = v_nom || ' salió de la mesa', version = version + 1, actualizada = now() where codigo = v_cod;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ───────────── permisos: cerrado por defecto ─────────────
revoke execute on function public._dom_n(text), public._dom_eq(text, int), public._dom_suma(jsonb), public._dom_hash(text),
  public._dom_golpe(text, int), public._dom_nombre(text, int), public._dom_repartir(text),
  public._dom_cerrar(text, text, int, int, int, boolean, text) from public, anon, authenticated;
revoke execute on function public.dom_crear(text, text, text, int, boolean, boolean), public.dom_unirse(text, text, text),
  public.dom_estado(text, text, int), public.dom_jugar(text, text, int, int, text), public.dom_pasar(text, text),
  public.dom_siguiente(text, text), public.dom_nueva_partida(text, text), public.dom_salir(text, text) from public, anon, authenticated;
grant execute on function public.dom_crear(text, text, text, int, boolean, boolean), public.dom_unirse(text, text, text),
  public.dom_estado(text, text, int), public.dom_jugar(text, text, int, int, text), public.dom_pasar(text, text),
  public.dom_siguiente(text, text), public.dom_nueva_partida(text, text), public.dom_salir(text, text) to anon, authenticated;
