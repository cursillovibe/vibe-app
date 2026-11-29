-- =====================================================================
--  Materias del cursillo (28/11/2026)
--  Hasta ahora la app tenía fijas las 6 de Ingeniería. La dirección ahora agrega materias para otros cursos
--  (Medicina: Biología, Anatomía, Química, Castellano, Responsabilidad social; Becas: Matemática, Castellano)
--  desde Horario → Materias: nombre, abreviatura, color (el de la imagen del horario) y cursos donde se usa.
--  El código ("bio", "cast"…) es el que guardan las clases, los puntajes de los profes y las materias de la semana.
--  Las 6 de Ingeniería no se borran (el armado tiene reglas propias para Geometría, Aritmética y Álgebra);
--  una materia que ya se usó en el horario tampoco: se desactiva.
--  Se corre una vez en Supabase → SQL Editor (se puede volver a correr). También está al final de schema.sql.
-- =====================================================================
create table if not exists public.materias (
  codigo     text primary key check (codigo ~ '^[a-z][a-z0-9_]{1,19}$' and codigo <> 'examen'),
  nombre     text not null check (btrim(nombre) <> ''),
  corto      text not null default '',
  color      text not null default '#BFBFBF' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  programas  text[] not null default '{}',          -- cursos donde se usa (vacío = todos)
  orden      int not null default 0,
  activa     boolean not null default true,
  creado     timestamptz not null default now()
);
alter table public.materias enable row level security;

-- La ven todos (también la página de evaluación, sin cuenta); solo la dirección la cambia.
drop policy if exists materias_ver on public.materias;
create policy materias_ver on public.materias for select to anon, authenticated using (true);
drop policy if exists materias_alta on public.materias;
create policy materias_alta on public.materias for insert to authenticated with check (public.es_admin());
drop policy if exists materias_editar on public.materias;
create policy materias_editar on public.materias for update to authenticated using (public.es_admin()) with check (public.es_admin());
drop policy if exists materias_borrar on public.materias;
create policy materias_borrar on public.materias for delete to authenticated using (public.es_admin());
revoke all on public.materias from anon, authenticated;
grant select on public.materias to anon, authenticated;
grant insert, update, delete on public.materias to authenticated;

-- El código no cambia; las de Ingeniería y las que ya se usaron en el horario no se borran (se desactivan).
create or replace function public.materias_cuidar() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' then
    if new.codigo <> old.codigo then raise exception 'El código de una materia no se cambia'; end if;
    return new;
  end if;
  if old.codigo in ('arit', 'alg', 'geo', 'trig', 'calc', 'fis') then
    raise exception 'Las materias de Ingeniería no se borran: se pueden desactivar'; end if;
  if exists (select 1 from clases c where c.materia = old.codigo)
     or exists (select 1 from materias_semana m, jsonb_array_elements(case when jsonb_typeof(m.items) = 'array' then m.items else '[]' end) it where it ->> 'mat' = old.codigo)
     or exists (select 1 from horarios h, jsonb_each(case when jsonb_typeof(h.data) = 'object' then h.data else '{}' end) g,
                jsonb_array_elements(case when jsonb_typeof(g.value) = 'array' then g.value else '[]' end) s where s ->> 'materia' = old.codigo) then
    raise exception 'La materia % ya se usó en el horario: desactivala en lugar de borrarla', old.nombre; end if;
  return old;
end $$;
drop trigger if exists materias_cuidar on public.materias;
create trigger materias_cuidar before update or delete on public.materias for each row execute function public.materias_cuidar();

-- Las de siempre y las que pidió Guido (se pueden editar o desactivar)
insert into public.materias (codigo, nombre, corto, color, programas, orden) values
  ('arit', 'Aritmética', 'Arit.', '#595959', '{Ingeniería}', 1),
  ('alg', 'Álgebra', 'Álg.', '#000000', '{Ingeniería}', 2),
  ('geo', 'Geometría', 'Geom.', '#70AD47', '{Ingeniería}', 3),
  ('trig', 'Trigonometría', 'Trig.', '#FFFF00', '{Ingeniería}', 4),
  ('calc', 'Cálculo', 'Cálc.', '#BFBFBF', '{Ingeniería}', 5),
  ('fis', 'Física', 'Fís.', '#FF0000', '{Ingeniería}', 6),
  ('mat', 'Matemática', 'Mat.', '#4472C4', '{Becas}', 10),
  ('cast', 'Castellano', 'Cast.', '#FFC000', '{Medicina,Becas}', 11),
  ('bio', 'Biología', 'Bio.', '#00B050', '{Medicina}', 12),
  ('anat', 'Anatomía', 'Anat.', '#FF66CC', '{Medicina}', 13),
  ('quim', 'Química', 'Quím.', '#7030A0', '{Medicina}', 14),
  ('rs', 'Responsabilidad social', 'Resp. soc.', '#00B0F0', '{Medicina}', 15)
on conflict (codigo) do nothing;

-- Nombre de la materia para los avisos al celular (ahora sale de la tabla; "examen" sigue aparte)
create or replace function public.mat_nombre(m text) returns text
language sql stable set search_path = public as $$
  select coalesce((select x.nombre from public.materias x where x.codigo = m),
    case m when 'arit' then 'Aritmética' when 'alg' then 'Álgebra' when 'geo' then 'Geometría' when 'trig' then 'Trigonometría'
      when 'calc' then 'Cálculo' when 'fis' then 'Física' when 'examen' then 'Examen' else coalesce(m, '') end)
$$;
