-- ═════════════ MIGRACIÓN · Botón "Barajar fichas" (repartir de nuevo) ═════════════
-- Se aplica después de esquema.sql, migracion_pila.sql y migracion_regla30.sql.
--  · Solo se puede barajar mientras la mano está en juego y nadie ha puesto ficha todavía (la mesa está vacía).
--  · Reparte de nuevo las fichas de todos los jugadores sin cambiar los puntos ni el número de mano.
--  · En la primera mano la salida vuelve a ser el doble más alto de las nuevas fichas; en las demás, sale el mismo jugador.
--  · No se puede barajar cuando alguien ya llegó a la meta.

create or replace function public.dom_barajar(p_token text, p_codigo text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_cod text := upper(btrim(coalesce(p_codigo, ''))); s public.salas%rowtype; v_n int; v_mazo jsonb; v_i int; v_mano jsonb;
  v_sale int; v_salida jsonb; v_pila jsonb := '[]'::jsonb; v_nom text;
begin
  if p_token is null or length(p_token) < 24 or length(p_token) > 128 then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  select * into s from public.salas where codigo = v_cod for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  select nombre into v_nom from public.jugadores where codigo = v_cod and token_hash = public._dom_hash(p_token);
  if v_nom is null then return jsonb_build_object('ok', false, 'error', 'no_miembro'); end if;
  if s.estado <> 'jugando' then return jsonb_build_object('ok', false, 'error', 'no_aplica'); end if;
  if jsonb_array_length(s.tablero) > 0 then return jsonb_build_object('ok', false, 'error', 'ya_se_jugo'); end if;
  if exists (select 1 from jsonb_each_text(s.puntos) as p(k, v) where v::int >= s.meta) then
    return jsonb_build_object('ok', false, 'error', 'no_aplica');
  end if;
  if not public._dom_golpe('barajar:' || v_cod, 30) then return jsonb_build_object('ok', false, 'error', 'lento'); end if;

  v_n := public._dom_n(s.modo);
  select jsonb_agg(jsonb_build_array(a, b) order by random()) into v_mazo
    from (select a, b from generate_series(0, 6) a, generate_series(0, 6) b where b >= a) t;
  delete from public.manos where codigo = v_cod;
  for v_i in 0 .. v_n - 1 loop
    select jsonb_agg(m.f order by m.ord) into v_mano
      from (select f, ord from jsonb_array_elements(v_mazo) with ordinality as t(f, ord)
             where ord > v_i * 7 and ord <= (v_i + 1) * 7) m;
    insert into public.manos (codigo, asiento, fichas) values (v_cod, v_i, v_mano);
  end loop;
  if s.con_pila and s.modo = 'cara_a_cara' then
    select coalesce(jsonb_agg(m.f order by m.ord), '[]'::jsonb) into v_pila
      from (select f, ord from jsonb_array_elements(v_mazo) with ordinality as t(f, ord) where ord > v_n * 7) m;
  end if;

  if s.mano_num = 1 then      -- primera mano: sale otra vez el doble más alto de las fichas nuevas
    select m.asiento, t.f into v_sale, v_salida
      from public.manos m, jsonb_array_elements(m.fichas) as t(f)
     where m.codigo = v_cod
     order by ((t.f ->> 0)::int = (t.f ->> 1)::int) desc, (t.f ->> 0)::int + (t.f ->> 1)::int desc, greatest((t.f ->> 0)::int, (t.f ->> 1)::int) desc
     limit 1;
  else
    v_sale := s.turno; v_salida := s.salida;
  end if;

  update public.salas set turno = v_sale, salida = v_salida, pila = v_pila, pases = 0,
         evento = '🔀 ' || v_nom || ' barajó las fichas. Sale ' || public._dom_nombre(v_cod, v_sale),
         version = version + 1, actualizada = now()
   where codigo = v_cod;
  return jsonb_build_object('ok', true);
end $$;

revoke execute on function public.dom_barajar(text, text) from public, anon, authenticated;
grant execute on function public.dom_barajar(text, text) to anon, authenticated;
