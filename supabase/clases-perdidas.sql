-- VIBE · clases que perdió cada alumno (03/12/2026)
-- Cruza sus ausencias (y justificadas) con la clase de ese grupo, día y turno del horario: materia y tema.
-- Lo ven la oficina y la dirección, los profes que dan clase en su grupo y el propio alumno (nunca el profe de la clase).
-- Si ese día no había clase en el horario, materia y tema vienen vacíos.

create or replace function public.clases_perdidas(aid uuid)
returns table (fecha date, turno text, grupo_id uuid, marca text, materia text, tema text)
language sql stable security definer set search_path = public as $$
  select s.fecha, s.turno, s.grupo_id, s.marca::text, c.materia, c.tema
  from alumnos a
  join asistencia s on s.alumno_id = a.id and s.marca in ('A', 'J')
  left join clases c on c.grupo_id = s.grupo_id and c.fecha = s.fecha and c.turno = s.turno
  where a.id = aid
    and (public.es_staff() or a.user_id = auth.uid()
         or (a.grupo_id is not null and a.estado = 'activo' and public.da_clase(a.grupo_id)))
  order by s.fecha desc, s.turno
$$;
revoke execute on function public.clases_perdidas(uuid) from public, anon;
grant execute on function public.clases_perdidas(uuid) to authenticated;
