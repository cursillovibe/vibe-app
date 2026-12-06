-- VIBE · feriado de un solo grupo en una semana (06/12/2026)
-- Pedido de Guido: un día puede ser feriado (sin clase) para un grupo y no para otros (p. ej. Becas no viene el martes
-- 8/12 y los que rinden el miércoles sí). Los feriados de la semana (semanas.feriados) siguen valiendo para todos.
-- materias_semana.feriados: días sin clase de ese grupo en esa semana. El armado no pone clases ahí y publicar los saltea.

alter table public.materias_semana add column if not exists feriados text[] not null default '{}';
alter table public.materias_semana drop constraint if exists materias_semana_feriados_ok;
alter table public.materias_semana add constraint materias_semana_feriados_ok
  check (feriados <@ array['Lun','Mar','Mié','Jue','Vie','Sáb','Dom']::text[]);

create or replace function public.publicar_semana(sem uuid, con_profes boolean) returns int
language plpgsql security definer set search_path = public as $$
declare w semanas; h jsonb; g record; s jsonb; f date; code text; ex text; fg text[]; n int := 0; antes jsonb; despues jsonb;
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
    and c.nota_profe is null and c.notas_alumnos = '{}'::jsonb
    and not exists (select 1 from evaluaciones e where e.clase_id = c.id)
    and not exists (select 1 from asistencia a where a.grupo_id = c.grupo_id and a.fecha = c.fecha and a.turno = c.turno);
  for g in select key, value from jsonb_each(h) loop
    continue when not exists (select 1 from grupos gr where gr.id::text = g.key);
    for s in select value from jsonb_array_elements(g.value) loop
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
      insert into clases (grupo_id, fecha, turno, materia, tema, profesor_id, semana_id)
      values (g.key::uuid, f, s->>'turno', s->>'materia', nullif(s->>'tema', ''),
              case when s->>'materia' = 'examen' or not con_profes then null
                   else (select pr.id from profesores pr where pr.id::text = nullif(s->>'profe', '')) end, sem)
      on conflict (grupo_id, fecha, turno) do update
        set materia = excluded.materia, tema = excluded.tema, profesor_id = excluded.profesor_id, semana_id = excluded.semana_id;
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
