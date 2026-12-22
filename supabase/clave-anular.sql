-- Anular preguntas de un examen (22/12, pedido de Guido).
-- Si una pregunta estaba mal y se nota tarde, en la clave se marca como ANULADA ('x' en vez de la letra):
-- todos los que rindieron con la hoja reciben ese punto, marcaran lo que marcaran (también en blanco).
-- El puntaje máximo no cambia. Al guardar la clave se recalculan las notas de las hojas ya leídas.
-- Las notas cargadas a mano (sin hoja) no se tocan.

create or replace function public.guardar_clave(eid uuid, fmt text, cl jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare
  e examenes; n int; o int; k text; v text; ids uuid[]; mx numeric; r record; kc text; unica text; cambiadas int := 0; b int;
begin
  select * into e from examenes where id = eid;
  if not found then raise exception 'No existe ese examen'; end if;
  if not (es_staff() or da_clase(e.grupo_id)) then raise exception 'No podés cargar la clave de este examen'; end if;
  n := case fmt when 'ing' then 20 when 'becas' then 40 when 'med' then 60 end;
  o := case fmt when 'becas' then 4 else 5 end;
  if n is null then raise exception 'Formato de hoja desconocido'; end if;
  if cl is null or jsonb_typeof(cl) <> 'object' or cl = '{}'::jsonb then raise exception 'Falta la clave de respuestas'; end if;
  for k, v in select key, value #>> '{}' from jsonb_each(cl) loop
    if k not in ('1', '2', '3', '4') then raise exception 'Fila inválida: %', k; end if;
    -- una letra por pregunta, o 'x' = pregunta anulada (punto para todos)
    if v is null or length(v) <> n or v !~ ('^[a-' || substr('abcde', o, 1) || 'x]+$') then
      raise exception 'A la clave de la fila % le faltan respuestas: tienen que ser % (letras % o anulada)', k, n, upper(substr('abcde', 1, o));
    end if;
    if v !~ '[a-e]' then raise exception 'En la fila % están anuladas todas las preguntas', k; end if;
  end loop;
  if (select count(*) from jsonb_object_keys(cl)) = 1 then select value #>> '{}' into unica from jsonb_each(cl); end if;

  -- el mismo examen en todos sus grupos
  ids := array(select x.id from examenes x where x.id = eid or (e.comun is not null and x.comun = e.comun));
  -- con la cámara el puntaje máximo es la cantidad de preguntas: no se mezcla con notas cargadas a mano sobre otro máximo
  select max(x.maximo) into mx from examenes x where x.id = any(ids) and x.maximo <> n
    and exists (select 1 from notas nt where nt.examen_id = x.id and nt.respuestas is null);
  if mx is not null then
    raise exception 'Este examen ya tiene notas cargadas a mano sobre % puntos y la hoja tiene % preguntas. Borrá esas notas o creá otro examen para corregir con la cámara.', mx, n;
  end if;
  update examenes set maximo = n where id = any(ids) and maximo <> n;
  insert into examen_claves (examen_id, formato, preguntas, opciones, claves, editado_por, editado_en)
    select x, fmt, n, o, cl, auth.uid(), now() from unnest(ids) x
  on conflict (examen_id) do update set formato = excluded.formato, preguntas = excluded.preguntas, opciones = excluded.opciones,
    claves = excluded.claves, editado_por = excluded.editado_por, editado_en = excluded.editado_en;

  -- si se corrigió la clave (o se anuló una pregunta), se recalculan las notas de las hojas ya leídas
  for r in select nt.examen_id, nt.alumno_id, nt.respuestas, nt.fila, nt.nota from notas nt where nt.examen_id = any(ids) and nt.respuestas is not null loop
    kc := coalesce(unica, cl ->> r.fila::text);
    if kc is null then continue; end if;
    select count(*) into b from generate_series(1, n) i where substr(kc, i, 1) = 'x' or substr(r.respuestas, i, 1) = substr(kc, i, 1);
    if b <> r.nota then
      update notas set nota = b where examen_id = r.examen_id and alumno_id = r.alumno_id;
      cambiadas := cambiadas + 1;
    end if;
  end loop;
  return cambiadas;
end $$;
revoke all on function public.guardar_clave(uuid, text, jsonb) from public, anon;
grant execute on function public.guardar_clave(uuid, text, jsonb) to authenticated;
