-- Corregir solo las primeras N preguntas de la hoja (22/12, pedido de Guido).
-- La hoja de Becas tiene 40 ítems, pero hay exámenes de 20: la clave puede ser más corta que la hoja.
-- La clave de cada fila tiene tantas letras como preguntas se corrigen (todas las filas igual);
-- las marcas de más abajo no cuentan. El puntaje máximo del examen = preguntas que se corrigen.
-- Sigue valiendo 'x' = pregunta anulada (clave-anular.sql).

create or replace function public.guardar_clave(eid uuid, fmt text, cl jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare
  e examenes; n int; o int; m int; k text; v text; ids uuid[]; mx numeric; r record; kc text; unica text; cambiadas int := 0; b int;
begin
  select * into e from examenes where id = eid;
  if not found then raise exception 'No existe ese examen'; end if;
  if not (es_staff() or da_clase(e.grupo_id)) then raise exception 'No podés cargar la clave de este examen'; end if;
  n := case fmt when 'ing' then 20 when 'becas' then 40 when 'med' then 60 end;   -- preguntas de la hoja
  o := case fmt when 'becas' then 4 else 5 end;
  if n is null then raise exception 'Formato de hoja desconocido'; end if;
  if cl is null or jsonb_typeof(cl) <> 'object' or cl = '{}'::jsonb then raise exception 'Falta la clave de respuestas'; end if;
  for k, v in select key, value #>> '{}' from jsonb_each(cl) loop
    if k not in ('1', '2', '3', '4') then raise exception 'Fila inválida: %', k; end if;
    if v is null or length(v) = 0 then raise exception 'Falta la clave de la fila %', k; end if;
    if length(v) > n then raise exception 'La hoja tiene % preguntas y la clave de la fila % tiene más', n, k; end if;
    -- todas las filas corrigen la misma cantidad de preguntas
    if m is null then m := length(v); elsif length(v) <> m then raise exception 'Todas las filas tienen que corregir la misma cantidad de preguntas'; end if;
    -- una letra por pregunta, o 'x' = pregunta anulada (punto para todos)
    if v !~ ('^[a-' || substr('abcde', o, 1) || 'x]+$') then
      raise exception 'A la clave de la fila % le faltan respuestas: tienen que ser % (letras % o anulada)', k, m, upper(substr('abcde', 1, o));
    end if;
    if v !~ '[a-e]' then raise exception 'En la fila % están anuladas todas las preguntas', k; end if;
  end loop;
  if (select count(*) from jsonb_object_keys(cl)) = 1 then select value #>> '{}' into unica from jsonb_each(cl); end if;

  -- el mismo examen en todos sus grupos
  ids := array(select x.id from examenes x where x.id = eid or (e.comun is not null and x.comun = e.comun));
  -- con la cámara el puntaje máximo es la cantidad de preguntas que se corrigen: no se mezcla con notas a mano sobre otro máximo
  select max(x.maximo) into mx from examenes x where x.id = any(ids) and x.maximo <> m
    and exists (select 1 from notas nt where nt.examen_id = x.id and nt.respuestas is null);
  if mx is not null then
    raise exception 'Este examen ya tiene notas cargadas a mano sobre % puntos y se corrigen % preguntas. Borrá esas notas o creá otro examen para corregir con la cámara.', mx, m;
  end if;
  update examenes set maximo = m where id = any(ids) and maximo <> m;
  insert into examen_claves (examen_id, formato, preguntas, opciones, claves, editado_por, editado_en)
    select x, fmt, m, o, cl, auth.uid(), now() from unnest(ids) x
  on conflict (examen_id) do update set formato = excluded.formato, preguntas = excluded.preguntas, opciones = excluded.opciones,
    claves = excluded.claves, editado_por = excluded.editado_por, editado_en = excluded.editado_en;

  -- si se corrigió la clave (o se anuló una pregunta, o cambió cuántas se corrigen), se recalculan las hojas ya leídas
  for r in select nt.examen_id, nt.alumno_id, nt.respuestas, nt.fila, nt.nota from notas nt where nt.examen_id = any(ids) and nt.respuestas is not null loop
    kc := coalesce(unica, cl ->> r.fila::text);
    if kc is null then continue; end if;
    select count(*) into b from generate_series(1, m) i where substr(kc, i, 1) = 'x' or substr(r.respuestas, i, 1) = substr(kc, i, 1);
    if b <> r.nota then
      update notas set nota = b where examen_id = r.examen_id and alumno_id = r.alumno_id;
      cambiadas := cambiadas + 1;
    end if;
  end loop;
  return cambiadas;
end $$;
revoke all on function public.guardar_clave(uuid, text, jsonb) from public, anon;
grant execute on function public.guardar_clave(uuid, text, jsonb) to authenticated;
