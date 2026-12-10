-- VIBE · indicaciones de cada clase y nota para el próximo profe (10/12/2026)
-- Pedido de Guido: que el profe toque su clase y vea todo lo que la dirección escribió (cómo darla, hasta dónde llegar),
-- y que el profe de una clase le deje una nota al de la siguiente (desde dónde seguir, qué no llegó a dar).
-- 1. clases.indicaciones: para el profe (los alumnos no la ven; mi_horario no la devuelve). Sale de "Indicaciones" de cada
--    materia en Armar horario (items[].ind de materias_semana) al publicar; la dirección también la edita en la clase.
-- 2. clases.nota_sig (+ por, en): nota del profe de esa clase para los que siguen. La deja el profe de la clase
--    (horario, la dio o pidió el cambio) desde el día de la clase hasta 7 días después; la oficina y la dirección siempre.
-- 3. detalle_clase(g, f, t): lo que ve el profe al tocar su clase (tema, indicaciones, su nota y las notas anteriores).
-- 4. publicar_semana / despublicar_horario no borran clases con nota; push_mensajes avisa si hay indicaciones o nota.

alter table public.clases add column if not exists indicaciones text;
alter table public.clases add column if not exists nota_sig text;
alter table public.clases add column if not exists nota_sig_por uuid references auth.users(id) on delete set null;
alter table public.clases add column if not exists nota_sig_en timestamptz;

-- ¿esta clase es del profe que pregunta? (del horario, la dio, o pidió el cambio y no se lo rechazaron)
create or replace function public.es_mi_clase(g uuid, f date, t text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.mi_profesor() is not null and (
    exists (select 1 from clases c where c.grupo_id = g and c.fecha = f and c.turno = t
            and (c.profesor_id = public.mi_profesor() or c.dictada_por = public.mi_profesor()))
    or exists (select 1 from cambios x where x.grupo_id = g and x.fecha = f and x.turno = t
               and x.profesor_id = public.mi_profesor() and x.estado <> 'rechazado'))
$$;

-- notas que dejaron en clases anteriores del mismo grupo (21 días): las de las 3 clases anteriores
-- y la de la última clase de la misma materia (interna: la usan detalle_clase y push_mensajes)
create or replace function public.notas_previas_int(g uuid, f date, t text)
returns table (fecha date, turno text, materia text, tema text, autor uuid, autor_nombre text, nota text, nota_en timestamptz, misma_materia boolean)
language sql stable security definer set search_path = public as $$
  with yo as (select c.materia from clases c where c.grupo_id = g and c.fecha = f and c.turno = t),
  ant as (
    select x.*, row_number() over (order by x.fecha desc, (x.turno = 'Tarde') desc) as n
    from clases x
    where x.grupo_id = g and x.fecha >= f - 21
      and (x.fecha < f or (x.fecha = f and x.turno = 'Mañana' and t = 'Tarde')))
  select a.fecha, a.turno, a.materia, a.tema, a.nota_sig_por,
         coalesce((select nullif(btrim(p.nombre), '') from perfiles p where p.id = a.nota_sig_por), 'La dirección'),
         a.nota_sig, a.nota_sig_en, a.materia is not distinct from (select yo.materia from yo)
  from ant a
  where a.nota_sig is not null
    and (a.n <= 3 or a.n = (select min(b.n) from ant b where b.materia is not distinct from (select yo.materia from yo)))
  order by a.fecha desc, (a.turno = 'Tarde') desc
$$;
revoke all on function public.notas_previas_int(uuid, date, text) from public, anon, authenticated;

-- lo que ve el profe al tocar su clase (también la oficina y la dirección)
create or replace function public.detalle_clase(g uuid, f date, t text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare c clases; mia boolean; d date := public.hoy_py();
begin
  mia := public.es_mi_clase(g, f, t);
  if not (public.es_staff() or mia) then raise exception 'Solo el profe de esta clase puede verla'; end if;
  select * into c from clases x where x.grupo_id = g and x.fecha = f and x.turno = t;
  return jsonb_build_object(
    'materia', c.materia, 'tema', c.tema, 'indicaciones', c.indicaciones,
    'nota_sig', c.nota_sig, 'nota_sig_en', c.nota_sig_en,
    'nota_sig_autor', (select nullif(btrim(p.nombre), '') from perfiles p where p.id = c.nota_sig_por),
    'puede_nota', public.es_staff() or (mia and f <= d and f >= d - 7),
    'previas', coalesce((select jsonb_agg(to_jsonb(n) - 'autor' order by n.fecha desc, (n.turno = 'Tarde') desc)
                         from public.notas_previas_int(g, f, t) n), '[]'::jsonb));
end $$;
revoke all on function public.detalle_clase(uuid, date, text) from public, anon;
grant execute on function public.detalle_clase(uuid, date, text) to authenticated;

-- el profe de la clase deja (o borra, con texto vacío) la nota para los que siguen
create or replace function public.dejar_nota_siguiente(g uuid, f date, t text, nota text) returns void
language plpgsql security definer set search_path = public as $$
declare d date := public.hoy_py();
begin
  if t not in ('Mañana', 'Tarde') then raise exception 'Turno no válido'; end if;
  if not (public.es_staff() or (public.es_mi_clase(g, f, t) and f <= d and f >= d - 7)) then
    raise exception 'La nota la deja el profe de la clase, desde el día de la clase hasta 7 días después';
  end if;
  insert into clases (grupo_id, fecha, turno, nota_sig, nota_sig_por, nota_sig_en)
  values (g, f, t, nullif(left(btrim(coalesce(nota, '')), 2000), ''), auth.uid(), now())
  on conflict (grupo_id, fecha, turno) do update
    set nota_sig = excluded.nota_sig, nota_sig_por = excluded.nota_sig_por, nota_sig_en = excluded.nota_sig_en;
end $$;
revoke all on function public.dejar_nota_siguiente(uuid, date, text, text) from public, anon;
grant execute on function public.dejar_nota_siguiente(uuid, date, text, text) to authenticated;

-- indicaciones de cada bloque del borrador: se toman de las materias de la semana (items[].ind) en orden de días;
-- cada materia se usa una vez (misma materia y tema; si no, misma materia sin tema; si no, misma materia)
create or replace function public.ind_bloques(bl jsonb, items jsonb) returns jsonb
language plpgsql immutable as $$
declare res jsonb := '[]'::jsonb; usados int[] := '{}'; b record; i int; k int; n int := coalesce(jsonb_array_length(items), 0);
  ind text; dias text[] := array['Lun','Mar','Mié','Jue','Vie','Sáb','Dom'];
begin
  if bl is null or jsonb_typeof(bl) <> 'array' then return '[]'::jsonb; end if;
  if items is null or jsonb_typeof(items) <> 'array' then n := 0; end if;
  for b in select x.v, x.o from jsonb_array_elements(bl) with ordinality x(v, o)
           order by array_position(dias, x.v->>'day') nulls last, (x.v->>'turno') = 'Tarde', x.o loop
    ind := null; k := null;
    if jsonb_typeof(b.v) = 'object' and coalesce(b.v->>'materia', '') <> '' then
      for pasada in 1..3 loop
        exit when k is not null;
        for i in 0 .. n - 1 loop
          continue when i = any(usados) or (items->i->>'mat') is distinct from (b.v->>'materia');
          continue when pasada = 1 and coalesce(items->i->>'tema', '') <> coalesce(b.v->>'tema', '');
          continue when pasada = 2 and coalesce(items->i->>'tema', '') <> '';
          k := i; exit;
        end loop;
      end loop;
      if k is not null then usados := usados || k; ind := nullif(btrim(coalesce(items->k->>'ind', '')), ''); end if;
    end if;
    res := res || jsonb_build_array(case when jsonb_typeof(b.v) = 'object' then b.v || jsonb_build_object('ind', ind) else b.v end);
  end loop;
  return res;
end $$;

create or replace function public.publicar_semana(sem uuid, con_profes boolean) returns int
language plpgsql security definer set search_path = public as $$
declare w semanas; h jsonb; g record; s jsonb; f date; code text; ex text; fg text[]; bl jsonb; n int := 0; antes jsonb; despues jsonb;
  dias text[] := array['Lun','Mar','Mié','Jue','Vie','Sáb','Dom'];
begin
  if not public.es_admin() then raise exception 'Solo la dirección publica el horario'; end if;
  select * into w from semanas where id = sem;
  if not found then raise exception 'No existe la semana'; end if;
  if not con_profes and w.publicada is not null then
    raise exception 'El horario de esta semana ya está publicado para profes y alumnos: si cambiaste algo, usá Publicar cambios'; end if;
  select data into h from horarios where semana_id = sem order by generado desc limit 1;
  if h is null then raise exception 'Todavía no se armó el horario de esta semana'; end if;
  antes := public.huella_alumnos(w.lunes);
  delete from clases c where c.fecha between w.lunes and w.lunes + 6 and c.dictada_por is null
    and c.nota_profe is null and c.notas_alumnos = '{}'::jsonb and c.nota_sig is null
    and not exists (select 1 from evaluaciones e where e.clase_id = c.id)
    and not exists (select 1 from asistencia a where a.grupo_id = c.grupo_id and a.fecha = c.fecha and a.turno = c.turno);
  for g in select key, value from jsonb_each(h) loop
    continue when not exists (select 1 from grupos gr where gr.id::text = g.key);
    bl := public.ind_bloques(g.value, (select m.items from materias_semana m where m.semana_id = sem and m.grupo_id::text = g.key));
    for s in select value from jsonb_array_elements(bl) loop
      continue when coalesce(s->>'materia', '') = '' or array_position(dias, s->>'day') is null;
      continue when (s->>'day') = any(w.feriados);
      select coalesce(gr.dias->>(s->>'day'), '-') into code from grupos gr where gr.id::text = g.key;
      ex := null; fg := null;
      select m.extra->>(s->>'day'), m.feriados into ex, fg from materias_semana m where m.semana_id = sem and m.grupo_id::text = g.key;
      ex := coalesce(ex, '-');
      continue when (s->>'day') = any(coalesce(fg, '{}'::text[]));   -- feriado (sin clase) solo para este grupo esta semana
      continue when not ((s->>'turno' = 'Mañana' and (code in ('M','MT') or ex in ('M','MT')))
                      or (s->>'turno' = 'Tarde' and (code in ('T','MT') or ex in ('T','MT'))));
      f := w.lunes + array_position(dias, s->>'day') - 1;
      insert into clases (grupo_id, fecha, turno, materia, tema, indicaciones, profesor_id, semana_id)
      values (g.key::uuid, f, s->>'turno', s->>'materia', nullif(s->>'tema', ''), nullif(btrim(coalesce(s->>'ind', '')), ''),
              case when s->>'materia' = 'examen' or not con_profes then null
                   else (select pr.id from profesores pr where pr.id::text = nullif(s->>'profe', '')) end, sem)
      on conflict (grupo_id, fecha, turno) do update
        set materia = excluded.materia, tema = excluded.tema, indicaciones = excluded.indicaciones, profesor_id = excluded.profesor_id, semana_id = excluded.semana_id;
      n := n + 1;
    end loop;
  end loop;
  -- los cambios ya aprobados por la dirección se mantienen aunque se vuelva a publicar
  if con_profes then
  update clases c set profesor_id = x.profesor_id
    from cambios x
   where x.estado = 'aprobado' and x.grupo_id = c.grupo_id and x.fecha = c.fecha and x.turno = c.turno
     and c.fecha between w.lunes and w.lunes + 6;
  end if;
  -- a qué grupos les salió o les cambió el horario (para avisarles solo a esos alumnos)
  despues := public.huella_alumnos(w.lunes);
  update semanas set
    publicada = case when con_profes then now() else publicada end,
    publicada_alumnos = case when con_profes then publicada_alumnos else now() end,
    aviso_alumnos = coalesce((select jsonb_object_agg(k, case when antes ? k then 'cambio' else 'nuevo' end)
                                from jsonb_object_keys(despues) k where despues ->> k is distinct from antes ->> k), '{}'::jsonb)
   where id = sem;
  return n;
end $$;
revoke all on function public.publicar_semana(uuid, boolean) from public, anon, authenticated;

create or replace function public.despublicar_horario(sem uuid) returns json
language plpgsql security definer set search_path = public as $$
declare w semanas; nq int; nr int;
begin
  if not public.es_admin() then raise exception 'Solo la dirección retira el horario'; end if;
  select * into w from semanas where id = sem;
  if not found then raise exception 'No existe la semana'; end if;
  delete from clases c where c.fecha between w.lunes and w.lunes + 6 and c.dictada_por is null
    and c.nota_profe is null and c.nota_sig is null and c.notas_alumnos = '{}'::jsonb
    and not exists (select 1 from evaluaciones e where e.clase_id = c.id)
    and not exists (select 1 from asistencia a where a.grupo_id = c.grupo_id and a.fecha = c.fecha and a.turno = c.turno);
  get diagnostics nq = row_count;
  select count(*) into nr from clases c where c.fecha between w.lunes and w.lunes + 6;
  update semanas set publicada = null, publicada_alumnos = null, aviso_alumnos = '{}'::jsonb where id = sem;
  return json_build_object('quitadas', nq, 'quedan', nr);
end $$;

create or replace function public.push_mensajes(tipo text, f date, sem uuid default null, actualizado boolean default false)
returns table (endpoint text, keys jsonb, titulo text, cuerpo text)
language plpgsql stable security definer set search_path = public as $$
declare cfg jsonb; w semanas; l date;
  dia text := (array['Domingo','Lunes','Martes','Miércoles','Jueves','Viernes','Sábado'])[extract(dow from f)::int + 1] || ' ' || to_char(f, 'FMDD/FMMM');
begin
  select coalesce(c.valor->'push', '{}'::jsonb) into cfg from config c where c.clave = 'general';
  cfg := coalesce(cfg, '{}'::jsonb);
  if tipo in ('noche', 'manana') then
    -- profes: sus clases de ese día (los exámenes no tienen profe)
    if coalesce((cfg->>(case when tipo = 'noche' then 'prNoche' else 'prManana' end))::boolean, true) then
      return query
      with cl as (
        select p.user_id,
          string_agg(public.mat_nombre(c.materia) || coalesce(' (' || nullif(btrim(c.tema), '') || ')', '') || ' en ' || g.nombre || ', '
                     || to_char(public.hora_turno(g.horas, c.turno), 'FMHH24:MI'), ' · ' order by public.hora_turno(g.horas, c.turno), g.orden, g.nombre) as txt,
          bool_or(nullif(btrim(c.indicaciones), '') is not null) as ind,
          bool_or(exists (select 1 from public.notas_previas_int(c.grupo_id, c.fecha, c.turno) np where np.autor is distinct from p.user_id)) as nota
        from clases c
        join grupos g on g.id = c.grupo_id and g.activo
        join profesores p on p.id = c.profesor_id and p.activo and p.user_id is not null
        where c.fecha = f and coalesce(c.materia, '') not in ('', 'examen')
        group by p.user_id)
      select s.endpoint, s.keys,
        case when tipo = 'noche' then 'Mañana das clase 📚' else 'Hoy das clase ☀️' end,
        case when tipo = 'noche' then dia || ': ' || cl.txt || '. Acordate de llamar lista desde la app.'
             else cl.txt || '. ¡Buena clase! No te olvides de llamar lista.' end
        || case when cl.nota and cl.ind then ' 📝 Tenés indicaciones y una nota del profe anterior: tocá la clase en la app.'
                when cl.nota then ' 📝 El profe anterior te dejó una nota: tocá la clase en la app.'
                when cl.ind then ' 📝 Tu clase tiene indicaciones: tocá la clase en la app.' else '' end
      from cl join push_subs s on s.user_id = cl.user_id;
    end if;
    -- alumnos: las clases de su grupo (sin el nombre del profe)
    if coalesce((cfg->>(case when tipo = 'noche' then 'alNoche' else 'alManana' end))::boolean, true) then
      return query
      with cl as (
        select a.user_id, bool_or(c.materia = 'examen') as ex,
          string_agg(case when c.materia = 'examen' then 'Examen' else public.mat_nombre(c.materia) end
                     || coalesce(' (' || nullif(btrim(c.tema), '') || ')', '') || ' a las ' || to_char(public.hora_turno(g.horas, c.turno), 'FMHH24:MI'),
                     ' · ' order by public.hora_turno(g.horas, c.turno)) as txt
        from alumnos a
        join grupos g on g.id = a.grupo_id and g.activo
        join clases c on c.grupo_id = a.grupo_id and c.fecha = f and coalesce(c.materia, '') <> ''
        where a.estado = 'activo' and a.user_id is not null
        group by a.user_id)
      select s.endpoint, s.keys,
        case when tipo = 'noche' then (case when cl.ex then 'Mañana tenés examen 📝' else 'Mañana tenés clase 🎒' end)
             else (case when cl.ex then 'Hoy tenés examen 📝' else 'Hoy tenés clase ☀️' end) end,
        case when tipo = 'noche' then cl.txt || (case when cl.ex then '. Repasá, prepará tus materiales y descansá bien. ¡Vos podés!'
                                                     else '. Prepará tus cosas para mañana: cuaderno, calculadora y materiales.' end)
             else cl.txt || (case when cl.ex then '. ¡Éxitos! No te olvides tus materiales.' else '. No te olvides tus materiales. ¡Te esperamos!' end) end
      from cl join push_subs s on s.user_id = cl.user_id;
    end if;
    -- oficina: su turno de ese día (los que le asignó la dirección)
    if coalesce((cfg->>(case when tipo = 'noche' then 'ofNoche' else 'ofManana' end))::boolean, true) then
      return query
      with ot as (
        select t.user_id, string_agg('de la ' || lower(t.turno), ' y ' order by array_position(array['Mañana', 'Tarde', 'Noche'], t.turno)) as ts
        from oficina_turnos t join perfiles pf on pf.id = t.user_id and pf.activo
        where t.fecha = f and t.estado = 'asignado'
        group by t.user_id)
      select s.endpoint, s.keys,
        case when tipo = 'noche' then 'Mañana te toca la oficina 🏢' else 'Hoy te toca la oficina ☀️' end,
        case when tipo = 'noche' then dia || ': turno ' || ot.ts || '. Acordate de marcar tu turno en la app cuando llegues.'
             else 'Turno ' || ot.ts || '. No te olvides de marcar tu turno en la app. ¡Buen día!' end
      from ot join push_subs s on s.user_id = ot.user_id;
    end if;
  elsif tipo = 'oficina' then
    -- turnos de la semana para cada persona de la oficina (lo manda la dirección desde Turnos oficina)
    return query
      select s.endpoint, s.keys,
        case when actualizado then 'Se actualizaron tus turnos 🏢' else 'Tus turnos en la oficina 🏢' end,
        'Semana del ' || to_char(f, 'FMDD/FMMM') || ' al ' || to_char(f + 6, 'FMDD/FMMM') || ': '
          || coalesce(x.ts || '. Miralos en Mis turnos.', 'esta semana no tenés turnos asignados.')
      from (select pf.id as user_id,
              (select string_agg(lower(left((array['Dom','Lun','Mar','Mié','Jue','Vie','Sáb'])[extract(dow from t.fecha)::int + 1], 3)) || ' ' || lower(t.turno), ' · '
                                 order by t.fecha, array_position(array['Mañana', 'Tarde', 'Noche'], t.turno))
               from oficina_turnos t where t.user_id = pf.id and t.fecha between f and f + 6 and t.estado = 'asignado') as ts
            from perfiles pf where pf.rol = 'oficina' and pf.activo) x
      join push_subs s on s.user_id = x.user_id;
  elsif tipo = 'publicado' then
    select * into w from semanas where id = sem;
    if not found then return; end if;
    -- profes: solo cuando se publica el horario completo (no cuando sale solo para alumnos)
    if w.publicada is not null then
    return query
      select s.endpoint, s.keys,
        case when actualizado then 'Se actualizó el horario 📅' else 'Salió el horario de la semana 📅' end,
        'Semana del ' || to_char(w.lunes, 'FMDD/FMMM') || ' al ' || to_char(w.lunes + 6, 'FMDD/FMMM') || ': '
          || case when x.n = 0 then 'esta semana no tenés clases asignadas.' when x.n = 1 then 'tenés 1 clase. Mirala en la app.'
                  else 'tenés ' || x.n || ' clases. Miralas en la app.' end
      from (select p.user_id, (select count(*) from clases c join grupos g on g.id = c.grupo_id and g.activo
                               where c.profesor_id = p.id and c.fecha between w.lunes and w.lunes + 6 and coalesce(c.materia, '') not in ('', 'examen')) as n
            from profesores p where p.activo and p.user_id is not null) x
      join push_subs s on s.user_id = x.user_id;
    end if;
    -- alumnos: solo los de grupos cuyo horario (materia y tema por día) salió o cambió en esta publicación
    return query
      select s.endpoint, s.keys,
        case when coalesce(w.aviso_alumnos, '{}'::jsonb) ->> a.grupo_id::text = 'cambio' then 'Se actualizó tu horario 📅' else 'Ya está tu horario de la semana 📅' end,
        'Semana del ' || to_char(w.lunes, 'FMDD/FMMM') || ' al ' || to_char(w.lunes + 6, 'FMDD/FMMM') || ': mirá en la app qué materia y qué tema tenés cada día.'
      from alumnos a
      join grupos g on g.id = a.grupo_id and g.activo
      join push_subs s on s.user_id = a.user_id
      where a.estado = 'activo' and coalesce(w.aviso_alumnos, '{}'::jsonb) ? a.grupo_id::text
        and exists (select 1 from clases c where c.grupo_id = a.grupo_id and c.fecha between w.lunes and w.lunes + 6 and coalesce(c.materia, '') <> '');
  elsif tipo = 'disp' then
    l := f - (extract(isodow from f)::int - 1) + 7;
    -- oficina: misma fecha límite que los profes
    if coalesce((cfg->>'ofDisp')::boolean, true) then
      return query
        select s.endpoint, s.keys, 'Tu disponibilidad para la oficina 🗓️',
          case extract(isodow from f)::int
            when 3 then 'Ya podés cargar tus turnos disponibles para la semana del ' || to_char(l, 'FMDD/FMMM') || ' en Mis turnos. Tenés tiempo hasta el sábado a las 17:00.'
            when 6 then '¡Último aviso! Hoy a las 17:00 cierra la carga de disponibilidad de la oficina para la semana del ' || to_char(l, 'FMDD/FMMM') || '.'
            else 'Te falta cargar tu disponibilidad para la oficina (semana del ' || to_char(l, 'FMDD/FMMM') || '). Cierra el sábado a las 17:00.' end
        from perfiles pf join push_subs s on s.user_id = pf.id
        where pf.rol = 'oficina' and pf.activo
          and not exists (select 1 from oficina_disp d join semanas sm on sm.id = d.semana_id where sm.lunes = l and d.user_id = pf.id and d.enviado);
    end if;
    if not coalesce((cfg->>'disp')::boolean, true) then return; end if;
    return query
      select s.endpoint, s.keys, 'Tu disponibilidad 🗓️',
        case extract(isodow from f)::int
          when 3 then 'Ya podés cargar tu disponibilidad para la semana del ' || to_char(l, 'FMDD/FMMM') || '. Tenés tiempo hasta el sábado a las 17:00.'
          when 6 then '¡Último aviso! Hoy a las 17:00 cierra la carga de disponibilidad para la semana del ' || to_char(l, 'FMDD/FMMM') || '.'
          else 'Te falta cargar tu disponibilidad para la semana del ' || to_char(l, 'FMDD/FMMM') || '. Cierra el sábado a las 17:00.' end
      from profesores p join push_subs s on s.user_id = p.user_id
      where p.activo
        and not exists (select 1 from disponibilidad d join semanas sm on sm.id = d.semana_id where sm.lunes = l and d.profesor_id = p.id and d.enviado);
  end if;
end $$;
