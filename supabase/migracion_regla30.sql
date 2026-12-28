-- ═════════════ MIGRACIÓN · Regla de los 30 solo al salir la mano ═════════════
-- Se aplica después de esquema.sql y migracion_pila.sql.
--  · El +30 se da solo en la primera jugada de la mano: quien sacó (la ficha de salida está sola en la mesa)
--    se anota 30 si el siguiente jugador no puede salir y tiene que pasar o recargar de la pila sin jugar.
--  · Se quitan los otros +30: tres pases seguidos (parejas) y recargas de la pila a mitad de la mano.
--  · Si el siguiente sí puede jugar tras recargar, no pasa y no hay +30.
--  · Con la opción "pase" desactivada en la mesa, no hay +30.

create or replace function public.dom_pasar(p_token text, p_codigo text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_cod text := upper(btrim(coalesce(p_codigo, ''))); s public.salas%rowtype; v_seat int; v_n int; v_mano jsonb; v_pases int; v_nom text;
  v_s1 int; v_s2 int; v_eq int; v_pts int; v_pu jsonb; v_k text; v_txt text;
  v_pila jsonb; v_robadas int := 0; v_f jsonb; v_jugable boolean := false; v_fa int; v_fb int; v_inicio boolean;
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
  -- regla de los 30: solo cuenta si la mesa tiene únicamente la ficha de salida y nadie ha pasado todavía
  v_inicio := s.pase and jsonb_array_length(s.tablero) = 1 and s.pases = 0 and s.ultimo is not null;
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
    end if;

    if v_jugable then      -- ya tiene una ficha que sirve: le toca jugarla (no pasa, no hay +30)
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

  -- regla de los 30: el siguiente no pudo salir, así que quien sacó se anota 30
  if v_inicio then
    v_eq := public._dom_eq(s.modo, s.ultimo); v_k := 'p' || (v_eq + 1);
    v_pu := jsonb_set(s.puntos, array[v_k], to_jsonb((s.puntos ->> v_k)::int + 30));
    update public.salas set puntos = v_pu where codigo = v_cod;
    v_txt := '⚡ ¡Regla de los 30! ' || coalesce(public._dom_nombre(v_cod, s.ultimo), '') || ' gana +30';
    if (v_pu ->> v_k)::int >= s.meta then
      perform public._dom_cerrar(v_cod, 'pase_corrido', v_eq, 0, s.ultimo, false, v_txt);
      return jsonb_build_object('ok', true);
    end if;
  end if;
  update public.salas set turno = (v_seat + 1) % v_n, pases = v_pases, evento = v_txt, version = version + 1, actualizada = now() where codigo = v_cod;
  return jsonb_build_object('ok', true);
end $$;
