-- ═════════════ MIGRACIÓN · Pila de 14 fichas (cara a cara) y +30 por recarga ═════════════
-- Se aplica sobre el esquema de esquema.sql. Solo afecta mesas de 2 jugadores creadas con p_pila = true.
-- Reglas:
--  · Con pila: cada jugador recibe 7 y las 14 sobrantes quedan boca abajo en la pila (nadie puede verlas).
--  · Si el jugador en turno no puede jugar, recarga de la pila hasta encontrar una ficha que sirva.
--  · Cuando el rival tiene que recargar, quien puso la última ficha se anota +30.
--  · Sin pila: todo igual que antes (7 fichas cada uno, sin recarga y sin +30).

alter table public.salas add column if not exists con_pila boolean not null default false;
alter table public.salas add column if not exists pila jsonb not null default '[]'::jsonb;

-- ───────────── reparto: si hay pila, las 14 sobrantes se guardan en la pila ─────────────
create or replace function public._dom_repartir(p_codigo text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  s public.salas%rowtype; v_n int; v_mazo jsonb; v_i int; v_mano jsonb; v_sale int; v_salida jsonb; v_pila jsonb := '[]'::jsonb;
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
  if s.con_pila and s.modo = 'cara_a_cara' then
    select coalesce(jsonb_agg(m.f order by m.ord), '[]'::jsonb) into v_pila
      from (select f, ord from jsonb_array_elements(v_mazo) with ordinality as t(f, ord) where ord > v_n * 7) m;
  end if;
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
         ultimo = null, mano_num = mano_num + 1, salida = v_salida, resumen = null, pila = v_pila,
         evento = format('Mano %s: sale %s', mano_num + 1, public._dom_nombre(p_codigo, v_sale)),
         version = version + 1, actualizada = now()
   where codigo = p_codigo;
end $$;

-- ───────────── crear mesa: nuevo parámetro p_pila (solo cara a cara) ─────────────
drop function if exists public.dom_crear(text, text, text, int, boolean, boolean);
create or replace function public.dom_crear(p_token text, p_nombre text, p_modo text default 'parejas', p_meta int default 200,
                                            p_pase boolean default true, p_capicua boolean default true, p_pila boolean default false) returns jsonb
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
  insert into public.salas (codigo, modo, meta, pase, capicua, con_pila, evento, version)
    values (v_cod, p_modo, p_meta, coalesce(p_pase, true), coalesce(p_capicua, true),
            coalesce(p_pila, false) and p_modo = 'cara_a_cara', v_nombre || ' creó la mesa', 1);
  insert into public.jugadores (codigo, asiento, nombre, token_hash) values (v_cod, 0, v_nombre, v_h);
  return jsonb_build_object('ok', true, 'codigo', v_cod, 'asiento', 0);
end $$;

-- ───────────── estado: informa si hay pila y cuántas fichas quedan (nunca cuáles) ─────────────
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
    'con_pila', s.con_pila, 'pila_n', coalesce(jsonb_array_length(s.pila), 0),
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

-- ───────────── pasar: si hay pila, primero recarga; si recarga, el que puso la última ficha se anota +30 ─────────────
create or replace function public.dom_pasar(p_token text, p_codigo text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_cod text := upper(btrim(coalesce(p_codigo, ''))); s public.salas%rowtype; v_seat int; v_n int; v_mano jsonb; v_pases int; v_nom text;
  v_s1 int; v_s2 int; v_eq int; v_pts int; v_pu jsonb; v_k text; v_txt text;
  v_pila jsonb; v_robadas int := 0; v_f jsonb; v_jugable boolean := false; v_fa int; v_fb int;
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
  v_txt := v_nom || ' pasó';

  -- cara a cara con pila: no puede jugar, así que recarga de la pila hasta encontrar una ficha que sirva
  if s.con_pila and s.modo = 'cara_a_cara' and jsonb_array_length(s.pila) > 0 then
    v_pila := s.pila;
    while jsonb_array_length(v_pila) > 0 loop
      v_f := v_pila -> 0;
      v_pila := v_pila - 0;
      v_mano := v_mano || jsonb_build_array(v_f);
      v_robadas := v_robadas + 1;
      v_fa := (v_f ->> 0)::int; v_fb := (v_f ->> 1)::int;
      if v_fa in (s.izq, s.der) or v_fb in (s.izq, s.der) then v_jugable := true; exit; end if;
    end loop;
    update public.manos set fichas = v_mano where codigo = v_cod and asiento = v_seat;
    update public.salas set pila = v_pila where codigo = v_cod;

    if v_robadas > 0 then
      v_txt := v_nom || ' recargó ' || v_robadas || ' de la pila';
      if s.ultimo is not null then      -- el rival tuvo que recargar: quien puso la última ficha se anota 30
        v_eq := public._dom_eq(s.modo, s.ultimo); v_k := 'p' || (v_eq + 1);
        v_pu := jsonb_set(s.puntos, array[v_k], to_jsonb((s.puntos ->> v_k)::int + 30));
        update public.salas set puntos = v_pu where codigo = v_cod;
        v_txt := v_nom || ' recargó de la pila. ¡+30 para ' || coalesce(public._dom_nombre(v_cod, s.ultimo), '') || '!';
        if (v_pu ->> v_k)::int >= s.meta then
          perform public._dom_cerrar(v_cod, 'pase_corrido', v_eq, 0, s.ultimo, false, v_txt);
          return jsonb_build_object('ok', true);
        end if;
      end if;
    end if;

    if v_jugable then      -- ya tiene una ficha que sirve: le toca jugarla (no pasa)
      update public.salas set evento = v_txt, version = version + 1, actualizada = now() where codigo = v_cod;
      return jsonb_build_object('ok', true);
    end if;
    if v_robadas > 0 then v_txt := v_txt || ' y pasó'; end if;
  end if;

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

-- ───────────── permisos de las funciones nuevas o recreadas ─────────────
revoke execute on function public.dom_crear(text, text, text, int, boolean, boolean, boolean) from public, anon, authenticated;
grant execute on function public.dom_crear(text, text, text, int, boolean, boolean, boolean) to anon, authenticated;
