-- =====================================================================
--  VIBE App · esquema de base de datos (Supabase / Postgres)
--  Roles: admin (dirección), oficina, profe, alumno
--  Se corre una sola vez en: Supabase → SQL Editor → New query → Run
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- tablas ----------------------------------------------------

create table if not exists public.perfiles (
  id      uuid primary key references auth.users(id) on delete cascade,
  email   text not null,
  nombre  text not null default '',
  tel     text,
  rol     text not null default 'alumno' check (rol in ('admin','oficina','profe','alumno')),
  activo  boolean not null default true,
  creado  timestamptz not null default now()
);

-- Configuración visible para todos los usuarios con sesión (nombre del cursillo, mensaje, logo…)
create table if not exists public.config (
  clave text primary key,
  valor jsonb not null default '{}'::jsonb
);

-- Configuración privada: solo la lee la base (correos de dirección)
create table if not exists public.config_privada (
  clave text primary key,
  valor jsonb not null
);

create table if not exists public.grupos (
  id        uuid primary key default gen_random_uuid(),
  nombre    text not null,
  programa  text,
  horario   text,
  inicio    date,
  fin       date,
  activo    boolean not null default true,
  plan      jsonb not null default '[]'::jsonb,  -- [{id:"mat"|"c1"…, concepto, monto, venc}]
  creado    timestamptz not null default now()
);

create table if not exists public.alumnos (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid unique references auth.users(id) on delete set null,
  email           text unique,
  nombre          text not null default '',
  apellido        text not null default '',
  ci              text,
  fecha_nac       date,
  tel             text,
  ciudad          text,
  colegio         text,
  encargado       text,
  encargado_tel   text,
  programa        text,                                 -- curso al que se inscribe (Ingeniería, Medicina, Becas, Ingreso a colegios…)
  ficha           jsonb not null default '{}'::jsonb,   -- resto de las preguntas de la ficha
  ficha_completa  boolean not null default false,
  ficha_fecha     timestamptz,
  aviso_enviado   boolean not null default false,
  grupo_id        uuid references public.grupos(id) on delete set null,
  estado          text not null default 'invitado' check (estado in ('invitado','pendiente','activo','baja')),
  descuento       numeric not null default 0 check (descuento between 0 and 100),
  cuota_especial  bigint check (cuota_especial is null or cuota_especial >= 0),
  mat_exonerada   boolean not null default false,
  obs             text,
  creado          timestamptz not null default now()
);
alter table public.alumnos add column if not exists programa text;
create index if not exists alumnos_grupo_idx on public.alumnos(grupo_id);
create index if not exists alumnos_user_idx  on public.alumnos(user_id);

-- Links de inscripción por curso: la oficina comparte un link y el alumno crea su cuenta solo
create table if not exists public.links_inscripcion (
  id        uuid primary key default gen_random_uuid(),
  codigo    text not null unique check (codigo ~ '^[a-z0-9-]{4,40}$'),
  titulo    text not null,
  programa  text,
  grupo_id  uuid references public.grupos(id) on delete set null,
  activo    boolean not null default true,
  creado    timestamptz not null default now()
);
alter table public.alumnos add column if not exists link_id uuid references public.links_inscripcion(id) on delete set null;

create sequence if not exists public.recibo_seq;

create table if not exists public.pagos (
  id              uuid primary key default gen_random_uuid(),
  nro             bigint not null unique default nextval('public.recibo_seq'),
  alumno_id       uuid not null references public.alumnos(id) on delete restrict,
  grupo_id        uuid references public.grupos(id) on delete set null,
  item            text not null,
  concepto        text not null,
  monto           bigint not null check (monto > 0),
  fecha           date not null default current_date,
  metodo          text not null default 'Efectivo',
  obs             text,
  registrado_por  uuid default auth.uid() references auth.users(id) on delete set null,
  creado          timestamptz not null default now()
);
create index if not exists pagos_alumno_idx on public.pagos(alumno_id);

create table if not exists public.asistencia (
  grupo_id   uuid not null references public.grupos(id) on delete cascade,
  fecha      date not null,
  turno      text not null default 'Mañana' constraint asistencia_turno_chk check (turno in ('Mañana','Tarde')),
  alumno_id  uuid not null references public.alumnos(id) on delete cascade,
  marca      char(1) not null check (marca in ('P','A','T','J')),
  por        uuid default auth.uid() references auth.users(id) on delete set null,
  act        timestamptz not null default now(),
  primary key (grupo_id, fecha, turno, alumno_id)
);
-- bases creadas antes del horario: se agrega el turno (mañana y tarde cuentan por separado)
alter table public.asistencia add column if not exists turno text not null default 'Mañana';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'asistencia_turno_chk') then
    alter table public.asistencia add constraint asistencia_turno_chk check (turno in ('Mañana','Tarde'));
  end if;
  if (select pg_get_constraintdef(oid) from pg_constraint where conrelid = 'public.asistencia'::regclass and contype = 'p') not like '%turno%' then
    alter table public.asistencia drop constraint asistencia_pkey;
    alter table public.asistencia add primary key (grupo_id, fecha, turno, alumno_id);
  end if;
end $$;
create index if not exists asistencia_alumno_idx on public.asistencia(alumno_id);

create table if not exists public.examenes (
  id          uuid primary key default gen_random_uuid(),
  grupo_id    uuid not null references public.grupos(id) on delete cascade,
  nombre      text not null,
  materia     text,
  fecha       date,
  maximo      numeric not null default 100 check (maximo > 0),
  creado_por  uuid default auth.uid() references auth.users(id) on delete set null,
  creado      timestamptz not null default now()
);

create table if not exists public.notas (
  examen_id  uuid not null references public.examenes(id) on delete cascade,
  alumno_id  uuid not null references public.alumnos(id) on delete cascade,
  nota       numeric not null check (nota >= 0),
  primary key (examen_id, alumno_id)
);

create table if not exists public.profe_grupos (
  profe_id  uuid not null references public.perfiles(id) on delete cascade,
  grupo_id  uuid not null references public.grupos(id) on delete cascade,
  primary key (profe_id, grupo_id)
);

-- ---------- horario de profes (antes app vibe-horarios) ----------------
-- Turno por día de cada grupo: {"Lun":"M","Mar":"T","Sáb":"MT",…}  - nada · M mañana · T tarde · MT doble
alter table public.grupos add column if not exists dias jsonb not null default '{}'::jsonb;
alter table public.grupos add column if not exists prioridad boolean not null default false;  -- recibe primero a los mejores profes
alter table public.grupos add column if not exists orden int not null default 0;
alter table public.grupos add column if not exists descripcion text;

-- Plantel. El correo vincula al profe con su cuenta de la app.
create table if not exists public.profesores (
  id        uuid primary key default gen_random_uuid(),
  user_id   uuid unique references auth.users(id) on delete set null,
  email     text unique,
  nombre    text not null,
  telefono  text,
  activo    boolean not null default true,
  creado    timestamptz not null default now()
);
-- Puntajes y pago por clase: solo los ve la dirección
create table if not exists public.profesores_puntajes (
  profesor_id  uuid primary key references public.profesores(id) on delete cascade,
  anios        numeric not null default 0 check (anios >= 0),
  manejo       numeric not null default 0 check (manejo between 0 and 10),
  punt         numeric not null default 0 check (punt between 0 and 10),
  scores       jsonb not null default '{}'::jsonb,   -- {"arit":8,"alg":10,"geo":null,…} null = no da la materia
  monto_clase  numeric not null default 0 check (monto_clase >= 0)
);
-- Una fila por semana (identificada por el lunes)
create table if not exists public.semanas (
  id                   uuid primary key default gen_random_uuid(),
  lunes                date not null unique check (extract(isodow from lunes) = 1),
  feriados             text[] not null default '{}',
  carga_abierta_hasta  timestamptz,         -- la dirección reabre la carga de disponibilidad hasta esta hora
  publicada            timestamptz,         -- última vez que se publicó el horario
  creado               timestamptz not null default now()
);
-- Disponibilidad que marca cada profe: {"Lun":{"Mañana":true,"Tarde":false},…}
create table if not exists public.disponibilidad (
  semana_id    uuid not null references public.semanas(id) on delete cascade,
  profesor_id  uuid not null references public.profesores(id) on delete cascade,
  dias         jsonb not null default '{}'::jsonb,
  enviado      boolean not null default false,
  act          timestamptz not null default now(),
  primary key (semana_id, profesor_id)
);
-- Materias de la semana por grupo, sin día: [{"mat":"alg","tema":"…","nivel":"alto","seguida":true,"dia":"Mié"}]
create table if not exists public.materias_semana (
  semana_id  uuid not null references public.semanas(id) on delete cascade,
  grupo_id   uuid not null references public.grupos(id) on delete cascade,
  items      jsonb not null default '[]'::jsonb,
  primary key (semana_id, grupo_id)
);
-- Borradores del horario armado: {"<grupo_id>":[{"day","turno","materia","tema","nivel","profe"}]}
create table if not exists public.horarios (
  id         uuid primary key default gen_random_uuid(),
  semana_id  uuid not null references public.semanas(id) on delete cascade,
  data       jsonb not null,
  generado   timestamptz not null default now()
);
create index if not exists horarios_semana_idx on public.horarios(semana_id, generado desc);
-- de dónde salió cada versión del borrador: 'motor' (armado automático) o 'manual' (cambio de la dirección)
alter table public.horarios add column if not exists origen text check (origen in ('motor', 'manual'));
-- Clases publicadas. Cuando un profe llama lista, la clase queda dictada por él.
create table if not exists public.clases (
  id           uuid primary key default gen_random_uuid(),
  grupo_id     uuid not null references public.grupos(id) on delete cascade,
  fecha        date not null,
  turno        text not null default 'Mañana' check (turno in ('Mañana','Tarde')),
  materia      text,                 -- arit · alg · geo · trig · calc · fis · examen (vacío = lista fuera del horario)
  tema         text,
  profesor_id  uuid references public.profesores(id) on delete set null,   -- el del horario
  semana_id    uuid references public.semanas(id) on delete set null,
  dictada_por  uuid references public.profesores(id) on delete set null,   -- el que llamó lista
  dictada_en   timestamptz,
  obs          text,
  unique (grupo_id, fecha, turno)
);
create index if not exists clases_fecha_idx on public.clases(fecha);
-- Notas del profe al llamar lista (las ve la oficina; el alumno no): de la clase y por alumno {"<alumno_id>":"se retiró 10:30"}
alter table public.clases add column if not exists nota_profe text;
alter table public.clases add column if not exists notas_alumnos jsonb not null default '{}'::jsonb;
alter table public.clases add column if not exists nota_por uuid references auth.users(id) on delete set null;
alter table public.clases add column if not exists nota_en timestamptz;

-- Pedidos de cambio: un profe va a dar (o ya dio) una clase que no estaba a su nombre en el horario.
-- Con el pedido ya puede llamar lista ese día; la clase le cuenta para el pago cuando la dirección lo aprueba.
create table if not exists public.cambios (
  id           uuid primary key default gen_random_uuid(),
  profesor_id  uuid not null references public.profesores(id) on delete cascade,   -- el que pide
  grupo_id     uuid not null references public.grupos(id) on delete cascade,
  fecha        date not null,
  turno        text not null check (turno in ('Mañana','Tarde')),
  motivo       text,
  estado       text not null default 'pendiente' check (estado in ('pendiente','aprobado','rechazado')),
  profe_antes  uuid references public.profesores(id) on delete set null,           -- el que la tenía en el horario
  creado       timestamptz not null default now(),
  resuelto_por uuid references auth.users(id) on delete set null,
  resuelto_en  timestamptz,
  unique (profesor_id, grupo_id, fecha, turno)
);
create index if not exists cambios_fecha_idx on public.cambios(fecha);

-- Turnos de la oficina (Mañana, Tarde, Noche): disponibilidad, turnos asignados y marcación del día.
create table if not exists public.oficina_disp (
  semana_id uuid not null references public.semanas(id) on delete cascade,
  user_id   uuid not null references public.perfiles(id) on delete cascade,
  dias      jsonb not null default '{}'::jsonb,       -- {"Lun":{"Mañana":true,"Noche":true}, ...}
  enviado   boolean not null default false,
  act       timestamptz not null default now(),
  primary key (semana_id, user_id)
);
create table if not exists public.oficina_turnos (
  id           uuid primary key default gen_random_uuid(),
  fecha        date not null,
  turno        text not null check (turno in ('Mañana','Tarde','Noche')),
  user_id      uuid not null references public.perfiles(id) on delete cascade,
  estado       text not null default 'asignado' check (estado in ('asignado','pendiente','rechazado')),
  motivo       text,             -- lo pidió la persona: turno fuera de lo que le armó la dirección
  marcado_en   timestamptz,      -- marcó el turno ese día; cuenta para el pago si está asignado
  creado       timestamptz not null default now(),
  resuelto_por uuid references auth.users(id) on delete set null,
  resuelto_en  timestamptz,
  unique (fecha, turno, user_id)
);
create index if not exists oficina_turnos_fecha_idx on public.oficina_turnos(fecha);
-- Pago por turno de cada persona de la oficina: solo la dirección
create table if not exists public.oficina_montos (
  user_id     uuid primary key references public.perfiles(id) on delete cascade,
  monto_turno integer not null default 0
);

-- Evaluación ANÓNIMA de las clases: un link por grupo y por día que se manda al grupo de WhatsApp.
-- La respuesta NO guarda quién respondió: ni cuenta, ni correo, ni celular, ni hora; solo la clase y las respuestas.
create table if not exists public.eval_links (
  token    text primary key,
  grupo_id uuid not null references public.grupos(id) on delete cascade,
  fecha    date not null,
  unique (grupo_id, fecha)
);
create table if not exists public.evaluaciones (
  id         uuid primary key default gen_random_uuid(),
  clase_id   uuid not null references public.clases(id) on delete cascade,
  general    smallint not null check (general between 1 and 5),     -- Muy mala … Excelente
  entendio   smallint check (entendio between 1 and 5),             -- Nada … Muy bien
  puntual    text check (puntual in ('si', 'tarde', 'muy_tarde')),
  dudas      text check (dudas in ('si', 'a_medias', 'no', 'sin_dudas')),
  termino    text check (termino in ('completa', 'antes', 'a_medias')),
  comentario text
);
create index if not exists evaluaciones_clase_idx on public.evaluaciones(clase_id);

-- ---------- funciones de permisos ------------------------------------

create or replace function public.mi_rol() returns text
language sql stable security definer set search_path = public as $$
  select rol from perfiles where id = auth.uid() and activo
$$;

create or replace function public.es_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select rol in ('admin','oficina') from perfiles where id = auth.uid() and activo), false)
$$;

create or replace function public.es_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select rol = 'admin' from perfiles where id = auth.uid() and activo), false)
$$;

-- Fecha de hoy en Paraguay (UTC-3 todo el año desde 2024)
create or replace function public.hoy_py() returns date
language sql stable as $$ select (now() at time zone 'UTC' - interval '3 hours')::date $$;

-- Fila del plantel de quien está usando la app (null si no es profe)
create or replace function public.mi_profesor() returns uuid
language sql stable security definer set search_path = public as $$
  select pr.id from profesores pr join perfiles p on p.id = pr.user_id
  where pr.user_id = auth.uid() and pr.activo and p.activo
$$;

-- Un profe ve un grupo si tiene clases ahí en el horario o pidió un cambio en ese grupo
-- (último mes y medio / próximas 3 semanas). No hay asignación manual de grupos.
create or replace function public.da_clase(g uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from perfiles p where p.id = auth.uid() and p.activo and p.rol = 'profe')
     and (exists (select 1 from clases c join profesores pr on pr.id = c.profesor_id
                  where pr.user_id = auth.uid() and c.grupo_id = g
                    and c.fecha between public.hoy_py() - 45 and public.hoy_py() + 21)
          or exists (select 1 from cambios x join profesores pr on pr.id = x.profesor_id
                     where pr.user_id = auth.uid() and x.grupo_id = g and x.estado <> 'rechazado'
                       and x.fecha between public.hoy_py() - 45 and public.hoy_py() + 21))
$$;

-- La carga de disponibilidad abre el miércoles anterior y cierra el sábado a las 17:00 (hora de Paraguay);
-- la dirección puede reabrirla con semanas.carga_abierta_hasta.
create or replace function public.carga_abierta(s uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from semanas w where w.id = s and (
    (now() at time zone 'UTC' - interval '3 hours') between (w.lunes - 5)::timestamp and (w.lunes - 2)::timestamp + interval '17 hours'
    or (w.carga_abierta_hasta is not null and now() < w.carga_abierta_hasta)))
$$;

-- El profe llama lista (y anota la clase) solo el día de la clase y solo si esa clase es suya en el horario
-- o pidió el cambio (pendiente o aprobado).
create or replace function public.puede_llamar(g uuid, f date, t text) returns boolean
language sql stable security definer set search_path = public as $$
  select f = public.hoy_py()
     and exists (select 1 from perfiles p where p.id = auth.uid() and p.activo and p.rol = 'profe')
     and (exists (select 1 from clases c where c.grupo_id = g and c.fecha = f and c.turno = t and c.profesor_id = public.mi_profesor())
          or exists (select 1 from cambios x where x.grupo_id = g and x.fecha = f and x.turno = t
                     and x.profesor_id = public.mi_profesor() and x.estado <> 'rechazado'))
$$;

create or replace function public.es_oficina() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select rol = 'oficina' from perfiles where id = auth.uid() and activo), false)
$$;

create or replace function public.mi_alumno() returns uuid
language sql stable security definer set search_path = public as $$
  select id from alumnos where user_id = auth.uid()
$$;

create or replace function public.mi_grupo() returns uuid
language sql stable security definer set search_path = public as $$
  select grupo_id from alumnos where user_id = auth.uid() and estado = 'activo'
$$;

create or replace function public.examen_de_clase(e uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from examenes x where x.id = e and public.da_clase(x.grupo_id))
$$;

create or replace function public.rendi_examen(e uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from notas n where n.examen_id = e and n.alumno_id = public.mi_alumno())
$$;

-- ---------- alta de usuarios -----------------------------------------
-- Cada usuario nuevo (invitado por la oficina) recibe un perfil.
-- Los correos listados en config_privada.admins entran como dirección.
create or replace function public.nuevo_usuario() returns trigger
language plpgsql security definer set search_path = public as $$
declare r text := 'alumno'; l links_inscripcion%rowtype;
begin
  if exists (select 1 from config_privada where clave = 'admins' and valor ? lower(new.email)) then
    r := 'admin';
  elsif exists (select 1 from profesores where lower(email) = lower(new.email) and activo) then
    r := 'profe';   -- está en el plantel: entra como profe
  end if;
  insert into perfiles (id, email, nombre, rol)
  values (new.id, lower(new.email), coalesce(new.raw_user_meta_data->>'nombre', ''), r)
  on conflict (id) do nothing;
  update alumnos set user_id = new.id where lower(email) = lower(new.email) and user_id is null;
  update profesores set user_id = new.id where lower(email) = lower(new.email) and user_id is null;
  -- se registró con un link de inscripción: se crea su ficha con el curso del link
  if r = 'alumno' and coalesce(new.raw_user_meta_data->>'codigo', '') <> '' then
    select * into l from links_inscripcion where codigo = lower(new.raw_user_meta_data->>'codigo') and activo;
    if found and not exists (select 1 from alumnos where user_id = new.id or lower(email) = lower(new.email)) then
      insert into alumnos (email, user_id, programa, grupo_id, link_id, estado)
      values (lower(new.email), new.id, l.programa, l.grupo_id, l.id, 'invitado');
    end if;
  end if;
  return new;
end $$;

-- Datos públicos de un link (para mostrar el nombre del curso antes de crear la cuenta)
create or replace function public.info_link(c text)
returns table (titulo text, programa text, activo boolean)
language sql stable security definer set search_path = public as $$
  select titulo, programa, activo from links_inscripcion where codigo = lower(c)
$$;

-- Un alumno que ya tenía cuenta entra con un link: se le crea la ficha si no tenía
create or replace function public.usar_link(c text) returns text
language plpgsql security definer set search_path = public as $$
declare l links_inscripcion%rowtype; mail text;
begin
  if auth.uid() is null then return 'sin_sesion'; end if;
  if exists (select 1 from alumnos where user_id = auth.uid()) then return 'ya_inscripto'; end if;
  if exists (select 1 from perfiles where id = auth.uid() and rol <> 'alumno') then return 'no_alumno'; end if;
  select * into l from links_inscripcion where codigo = lower(c) and activo;
  if not found then return 'link_invalido'; end if;
  select email into mail from perfiles where id = auth.uid();
  insert into alumnos (email, user_id, programa, grupo_id, link_id, estado) values (mail, auth.uid(), l.programa, l.grupo_id, l.id, 'invitado');
  return 'ok';
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.nuevo_usuario();

-- ---------- RPC: el alumno guarda su ficha -----------------------------
-- Solo toca los datos personales; grupo, estado y descuentos los maneja la oficina.
create or replace function public.guardar_mi_ficha(datos jsonb)
returns table (primera_vez boolean)
language plpgsql security definer set search_path = public as $$
declare a alumnos%rowtype;
begin
  select * into a from alumnos where user_id = auth.uid();
  if not found then raise exception 'No hay una ficha asociada a tu cuenta. Avisá a la oficina.'; end if;
  update alumnos set
    nombre        = coalesce(nullif(trim(datos->>'nombre'), ''), nombre),
    apellido      = coalesce(trim(datos->>'apellido'), apellido),
    ci            = nullif(trim(coalesce(datos->>'ci', ci)), ''),
    fecha_nac     = nullif(coalesce(datos->>'fecha_nac', fecha_nac::text), '')::date,
    tel           = nullif(trim(coalesce(datos->>'tel', tel)), ''),
    ciudad        = nullif(trim(coalesce(datos->>'ciudad', ciudad)), ''),
    colegio       = nullif(trim(coalesce(datos->>'colegio', colegio)), ''),
    encargado     = nullif(trim(coalesce(datos->>'encargado', encargado)), ''),
    encargado_tel = nullif(trim(coalesce(datos->>'encargado_tel', encargado_tel)), ''),
    ficha         = ficha || coalesce(datos->'ficha', '{}'::jsonb),
    ficha_completa = true,
    ficha_fecha   = coalesce(ficha_fecha, now()),
    estado        = case when estado = 'invitado' then 'pendiente' else estado end
  where id = a.id;
  update perfiles set nombre = (select trim(x.nombre || ' ' || x.apellido) from alumnos x where x.id = a.id)
  where id = auth.uid();
  return query select not a.ficha_completa;
end $$;

-- ---------- RPC: cómo le fue al alumno comparado con su grupo ----------
create or replace function public.mis_resultados()
returns table (examen_id uuid, promedio numeric, puesto int, rindieron int)
language sql stable security definer set search_path = public as $$
  with yo as (select id from alumnos where user_id = auth.uid()),
  mis as (select n.examen_id, n.nota from notas n where n.alumno_id = (select id from yo))
  select m.examen_id,
         round((select avg(n2.nota) from notas n2 where n2.examen_id = m.examen_id), 2),
         (select count(*) from notas n3 where n3.examen_id = m.examen_id and n3.nota > m.nota)::int + 1,
         (select count(*) from notas n4 where n4.examen_id = m.examen_id)::int
  from mis m
$$;

-- ---------- horario: clase dictada, semanas, publicación ---------------

-- Cuando un profe llama lista, la clase de ese grupo, día y turno queda dictada por él
-- (reemplaza la planilla firmada; sirve para el pago por clase). La primera lista manda.
create or replace function public.registrar_clase() returns trigger
language plpgsql security definer set search_path = public as $$
declare p uuid := public.mi_profesor();
begin
  if p is not null then
    insert into clases (grupo_id, fecha, turno, dictada_por, dictada_en)
    values (new.grupo_id, new.fecha, new.turno, p, now())
    on conflict (grupo_id, fecha, turno) do update
      set dictada_por = coalesce(clases.dictada_por, excluded.dictada_por),
          dictada_en  = coalesce(clases.dictada_en, excluded.dictada_en);
  end if;
  return new;
end $$;
drop trigger if exists asistencia_registra_clase on public.asistencia;
create trigger asistencia_registra_clase after insert or update on public.asistencia
  for each row execute function public.registrar_clase();

-- Devuelve (y si hace falta crea) la semana de ese lunes. La usan la dirección y los profes.
create or replace function public.abrir_semana(l date) returns public.semanas
language plpgsql security definer set search_path = public as $$
declare w semanas;
begin
  if not (public.es_staff() or public.mi_profesor() is not null) then raise exception 'Sin permiso'; end if;
  if extract(isodow from l) <> 1 then raise exception 'La semana tiene que empezar un lunes'; end if;
  insert into semanas (lunes) values (l) on conflict (lunes) do nothing;
  select * into w from semanas where lunes = l;
  return w;
end $$;

-- Publica el último horario armado de la semana: crea o actualiza las clases.
-- Las clases que ya tienen lista no se borran (quedan con su profe y su registro).
create or replace function public.publicar_horario(sem uuid) returns int
language plpgsql security definer set search_path = public as $$
declare w semanas; h jsonb; g record; s jsonb; f date; code text; n int := 0;
  dias text[] := array['Lun','Mar','Mié','Jue','Vie','Sáb','Dom'];
begin
  if not public.es_admin() then raise exception 'Solo la dirección publica el horario'; end if;
  select * into w from semanas where id = sem;
  if not found then raise exception 'No existe la semana'; end if;
  select data into h from horarios where semana_id = sem order by generado desc limit 1;
  if h is null then raise exception 'Todavía no se armó el horario de esta semana'; end if;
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
      continue when not ((s->>'turno' = 'Mañana' and code in ('M','MT')) or (s->>'turno' = 'Tarde' and code in ('T','MT')));
      f := w.lunes + array_position(dias, s->>'day') - 1;
      insert into clases (grupo_id, fecha, turno, materia, tema, profesor_id, semana_id)
      values (g.key::uuid, f, s->>'turno', s->>'materia', nullif(s->>'tema', ''),
              case when s->>'materia' = 'examen' then null
                   else (select pr.id from profesores pr where pr.id::text = nullif(s->>'profe', '')) end, sem)
      on conflict (grupo_id, fecha, turno) do update
        set materia = excluded.materia, tema = excluded.tema, profesor_id = excluded.profesor_id, semana_id = excluded.semana_id;
      n := n + 1;
    end loop;
  end loop;
  -- los cambios ya aprobados por la dirección se mantienen aunque se vuelva a publicar
  update clases c set profesor_id = x.profesor_id
    from cambios x
   where x.estado = 'aprobado' and x.grupo_id = c.grupo_id and x.fecha = c.fecha and x.turno = c.turno
     and c.fecha between w.lunes and w.lunes + 6;
  update semanas set publicada = now() where id = sem;
  return n;
end $$;

-- Retira el horario publicado de la semana (por ejemplo, si se publicó por error): profes y alumnos dejan de verlo
-- hasta que se vuelva a publicar. Las clases que ya tienen lista, observaciones o evaluaciones quedan (son registros).
create or replace function public.despublicar_horario(sem uuid) returns json
language plpgsql security definer set search_path = public as $$
declare w semanas; nq int; nr int;
begin
  if not public.es_admin() then raise exception 'Solo la dirección retira el horario'; end if;
  select * into w from semanas where id = sem;
  if not found then raise exception 'No existe la semana'; end if;
  delete from clases c where c.fecha between w.lunes and w.lunes + 6 and c.dictada_por is null
    and c.nota_profe is null and c.notas_alumnos = '{}'::jsonb
    and not exists (select 1 from evaluaciones e where e.clase_id = c.id)
    and not exists (select 1 from asistencia a where a.grupo_id = c.grupo_id and a.fecha = c.fecha and a.turno = c.turno);
  get diagnostics nq = row_count;
  select count(*) into nr from clases c where c.fecha between w.lunes and w.lunes + 6;
  update semanas set publicada = null where id = sem;
  return json_build_object('quitadas', nq, 'quedan', nr);
end $$;

-- Notas de la clase y por alumno. El profe solo en sus grupos y el mismo día; la oficina cualquier día.
create or replace function public.anotar_clase(g uuid, f date, t text, nota text, notas jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare limpio jsonb := '{}'::jsonb; k text; v text;
begin
  if t not in ('Mañana', 'Tarde') then raise exception 'Turno no válido'; end if;
  if not (public.es_staff() or public.puede_llamar(g, f, t)) then
    raise exception 'Solo podés anotar en tus clases y el mismo día';
  end if;
  for k, v in select key, value from jsonb_each_text(coalesce(notas, '{}'::jsonb)) loop
    if btrim(coalesce(v, '')) <> '' and exists (select 1 from alumnos a where a.id::text = k) then
      limpio := limpio || jsonb_build_object(k, left(btrim(v), 300));
    end if;
  end loop;
  insert into clases (grupo_id, fecha, turno, nota_profe, notas_alumnos, nota_por, nota_en)
  values (g, f, t, nullif(left(btrim(coalesce(nota, '')), 1000), ''), limpio, auth.uid(), now())
  on conflict (grupo_id, fecha, turno) do update
    set nota_profe = excluded.nota_profe, notas_alumnos = excluded.notas_alumnos, nota_por = excluded.nota_por, nota_en = excluded.nota_en;
end $$;

-- Grupos activos (solo nombre y días) para que el profe elija dónde pide un cambio
create or replace function public.grupos_lista()
returns table (id uuid, nombre text, dias jsonb, orden int)
language sql stable security definer set search_path = public as $$
  select g.id, g.nombre, g.dias, g.orden from grupos g
  where g.activo and (public.es_staff() or public.mi_profesor() is not null)
  order by g.orden, g.nombre
$$;

-- Qué clase hay en ese grupo, día y turno (para el pedido de cambio)
create or replace function public.info_clase(g uuid, f date, t text)
returns table (materia text, tema text, profe text)
language sql stable security definer set search_path = public as $$
  select c.materia, c.tema, pr.nombre from clases c left join profesores pr on pr.id = c.profesor_id
  where c.grupo_id = g and c.fecha = f and c.turno = t and (public.es_staff() or public.mi_profesor() is not null)
$$;

-- Clases publicadas de hoy (de grupos activos) que no son del profe: entre estas elige cuando hay un cambio a último momento
create or replace function public.clases_hoy()
returns table (grupo_id uuid, grupo text, turno text, materia text, tema text, profe text)
language sql stable security definer set search_path = public as $$
  select c.grupo_id, g.nombre, c.turno, c.materia, c.tema, pr.nombre
  from clases c join grupos g on g.id = c.grupo_id and g.activo
  left join profesores pr on pr.id = c.profesor_id
  where c.fecha = public.hoy_py() and c.materia is not null and c.materia <> 'examen'
    and public.mi_profesor() is not null and c.profesor_id is distinct from public.mi_profesor()
  order by (c.turno = 'Tarde'), g.orden, g.nombre
$$;

-- El profe pide dar una clase de HOY que no está a su nombre (cambio de profe). Solo clases que existen en el
-- horario publicado: no se pueden crear clases nuevas ni pedir otros días.
create or replace function public.pedir_cambio(g uuid, f date, t text, motivo text) returns uuid
language plpgsql security definer set search_path = public as $$
declare p uuid := public.mi_profesor(); r uuid;
begin
  if p is null or not exists (select 1 from perfiles where id = auth.uid() and activo and rol = 'profe') then
    raise exception 'Solo los profes piden cambios';
  end if;
  if t not in ('Mañana', 'Tarde') then raise exception 'Turno no válido'; end if;
  if f <> public.hoy_py() then raise exception 'Solo podés pedir cambios de clases de hoy'; end if;
  if not exists (select 1 from clases c join grupos gr on gr.id = c.grupo_id and gr.activo
                  where c.grupo_id = g and c.fecha = f and c.turno = t and c.materia is not null and c.materia <> 'examen') then
    raise exception 'Esa clase no está en el horario de hoy';
  end if;
  if exists (select 1 from clases where grupo_id = g and fecha = f and turno = t and profesor_id = p) then
    raise exception 'Esa clase ya está a tu nombre en el horario';
  end if;
  if exists (select 1 from cambios where profesor_id = p and grupo_id = g and fecha = f and turno = t and estado = 'rechazado') then
    raise exception 'La dirección ya rechazó ese cambio';
  end if;
  insert into cambios (profesor_id, grupo_id, fecha, turno, motivo, profe_antes)
  values (p, g, f, t, nullif(left(btrim(coalesce(motivo, '')), 300), ''),
          (select c.profesor_id from clases c where c.grupo_id = g and c.fecha = f and c.turno = t))
  on conflict (profesor_id, grupo_id, fecha, turno) do update set motivo = excluded.motivo
  returning id into r;
  return r;
end $$;

-- La dirección aprueba o rechaza. Aprobado: la clase pasa a nombre del profe que la pidió (y le cuenta para el pago).
create or replace function public.resolver_cambio(cid uuid, aprobar boolean) returns void
language plpgsql security definer set search_path = public as $$
declare x cambios;
begin
  if not public.es_admin() then raise exception 'Solo la dirección aprueba cambios'; end if;
  select * into x from cambios where id = cid for update;
  if not found then raise exception 'No existe el pedido'; end if;
  if x.profe_antes is null then
    select c.profesor_id into x.profe_antes from clases c
     where c.grupo_id = x.grupo_id and c.fecha = x.fecha and c.turno = x.turno and c.profesor_id is distinct from x.profesor_id;
  end if;
  update cambios set estado = case when aprobar then 'aprobado' else 'rechazado' end,
         resuelto_por = auth.uid(), resuelto_en = now(), profe_antes = x.profe_antes
   where id = cid;
  if aprobar then
    insert into clases (grupo_id, fecha, turno, profesor_id) values (x.grupo_id, x.fecha, x.turno, x.profesor_id)
    on conflict (grupo_id, fecha, turno) do update set profesor_id = excluded.profesor_id;
  elsif x.estado = 'aprobado' then
    -- se había aprobado y ahora se rechaza: la clase vuelve al profe del horario
    update clases set profesor_id = x.profe_antes
     where grupo_id = x.grupo_id and fecha = x.fecha and turno = x.turno and profesor_id = x.profesor_id;
  end if;
end $$;

-- Oficina: marcar el turno el mismo día (su firma)
create or replace function public.marcar_turno(tid uuid) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare r timestamptz;
begin
  if not public.es_staff() then raise exception 'Sin permiso'; end if;
  update oficina_turnos set marcado_en = coalesce(marcado_en, now())
   where id = tid and user_id = auth.uid() and fecha = public.hoy_py() and estado <> 'rechazado'
  returning marcado_en into r;
  if r is null then raise exception 'Solo podés marcar tus turnos y el mismo día'; end if;
  return r;
end $$;

-- Oficina: pedir un turno que no estaba en lo que armó la dirección (hoy o hasta 3 semanas adelante)
create or replace function public.pedir_turno(f date, t text, motivo text) returns uuid
language plpgsql security definer set search_path = public as $$
declare r uuid; e text;
begin
  if not public.es_oficina() then raise exception 'Solo el personal de oficina pide turnos'; end if;
  if t not in ('Mañana', 'Tarde', 'Noche') then raise exception 'Turno no válido'; end if;
  if f < public.hoy_py() or f > public.hoy_py() + 21 then raise exception 'Podés pedir turnos desde hoy hasta 3 semanas adelante'; end if;
  select estado into e from oficina_turnos where fecha = f and turno = t and user_id = auth.uid();
  if e = 'rechazado' then raise exception 'La dirección ya rechazó ese turno'; end if;
  if e is not null then raise exception 'Ya tenés ese turno'; end if;
  insert into oficina_turnos (fecha, turno, user_id, estado, motivo)
  values (f, t, auth.uid(), 'pendiente', nullif(left(btrim(coalesce(motivo, '')), 300), ''))
  returning id into r;
  return r;
end $$;

-- Cuando un profe cambia de correo: al poner en su fila del plantel el correo con el que ya creó su cuenta,
-- la cuenta se engancha sola a esa fila (conserva puntajes) y entra como profe.
create or replace function public.vincular_cuenta_profe() returns trigger
language plpgsql security definer set search_path = public as $$
declare u uuid;
begin
  if new.user_id is null and new.email is not null then
    select au.id into u from auth.users au
     where lower(au.email) = lower(new.email)
       and not exists (select 1 from profesores p where p.user_id = au.id and p.id is distinct from new.id)
       and not exists (select 1 from perfiles pf where pf.id = au.id and pf.rol in ('admin', 'oficina'))
       and not exists (select 1 from alumnos a where a.user_id = au.id);
    if u is not null then
      new.user_id := u;
      update perfiles set rol = 'profe', activo = true where id = u;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists profesores_vincular on public.profesores;
create trigger profesores_vincular before insert or update of email on public.profesores
  for each row execute function public.vincular_cuenta_profe();

-- La dirección engancha a mano una cuenta de profe (que entró con otro correo) a su fila del plantel.
-- La fila pasa a tener el correo de la cuenta y conserva sus puntajes.
create or replace function public.vincular_profe(pid uuid, uid uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e text;
begin
  if not public.es_admin() then raise exception 'Solo la dirección vincula cuentas'; end if;
  select lower(email) into e from auth.users where id = uid;
  if e is null then raise exception 'No existe esa cuenta'; end if;
  if exists (select 1 from perfiles where id = uid and rol in ('admin', 'oficina')) then raise exception 'Esa cuenta es de la dirección o de la oficina'; end if;
  if exists (select 1 from alumnos where user_id = uid) then raise exception 'Esa cuenta es de un alumno'; end if;
  if exists (select 1 from profesores where user_id = uid and id <> pid) then raise exception 'Esa cuenta ya está vinculada a otro profe'; end if;
  if exists (select 1 from profesores where lower(email) = e and id <> pid) then raise exception 'Otro profe del plantel ya tiene el correo %', e; end if;
  update profesores set user_id = uid, email = e, activo = true where id = pid;
  if not found then raise exception 'Ese profe ya no está en el plantel'; end if;
  update perfiles set rol = 'profe', activo = true where id = uid;
end $$;

-- La dirección borra un profe del plantel (ej. filas viejas de la app anterior). No deja borrar a quien ya dio
-- clases registradas (se perdería lo que hay que pagarle): a esos se los desactiva. Se borran sus puntajes,
-- disponibilidades y pedidos; las clases que tenía asignadas quedan sin profe; si tenía cuenta, pierde el acceso.
create or replace function public.borrar_profe(pid uuid) returns text
language plpgsql security definer set search_path = public as $$
declare p profesores; n int;
begin
  if not public.es_admin() then raise exception 'Solo la dirección borra profes'; end if;
  select * into p from profesores where id = pid;
  if not found then raise exception 'Ese profe ya no está en el plantel'; end if;
  if p.user_id = auth.uid() then raise exception 'No podés borrar tu propia fila'; end if;
  select count(*) into n from clases where dictada_por = pid;
  if n > 0 then
    raise exception 'Ya tiene % clase(s) dada(s) registrada(s). Desactivalo en vez de borrarlo, así no se pierde lo que hay que pagarle.', n;
  end if;
  if p.user_id is not null then update perfiles set activo = false where id = p.user_id and rol = 'profe'; end if;
  delete from profesores where id = pid;
  return case when p.user_id is not null then 'sin_acceso' else 'ok' end;
end $$;

-- Se puede evaluar una clase desde que empieza (mañana 8:00, tarde 13:30) hasta el día siguiente a la noche
create or replace function public.eval_abierta(f date, t text) returns boolean
language sql stable as $$
  select (now() at time zone 'UTC' - interval '3 hours') >= f + (case when t = 'Tarde' then time '13:30' else time '08:00' end)
     and public.hoy_py() <= f + 1
$$;

-- Link de evaluación del grupo para un día: lo saca la oficina/dirección o el profe que dio clase ese día
create or replace function public.link_evaluacion(g uuid, f date) returns text
language plpgsql security definer set search_path = public as $$
declare tk text; p uuid := public.mi_profesor();
begin
  if not (public.es_staff() or (p is not null and (
        exists (select 1 from clases c where c.grupo_id = g and c.fecha = f and (c.profesor_id = p or c.dictada_por = p))
     or exists (select 1 from cambios x where x.grupo_id = g and x.fecha = f and x.profesor_id = p and x.estado <> 'rechazado')))) then
    raise exception 'Solo la oficina o el profe de ese día sacan el link';
  end if;
  if f < public.hoy_py() - 1 or f > public.hoy_py() + 7 then raise exception 'Ese día ya no se puede evaluar'; end if;
  insert into eval_links (token, grupo_id, fecha) values (left(replace(gen_random_uuid()::text, '-', ''), 14), g, f)
  on conflict (grupo_id, fecha) do nothing;
  select token into tk from eval_links where grupo_id = g and fecha = f;
  return tk;
end $$;

-- Lo que ve el alumno al abrir el link (sin cuenta): grupo, día y las clases (sin nombre del profe)
create or replace function public.eval_info(tk text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('grupo', g.nombre, 'fecha', l.fecha, 'cerrada', public.hoy_py() > l.fecha + 1,
    'clases', coalesce((select json_agg(json_build_object('id', c.id, 'turno', c.turno, 'materia', c.materia, 'tema', c.tema,
                          'abierta', public.eval_abierta(c.fecha, c.turno), 'lista', x.presentes > 0, 'llena', x.presentes > 0 and x.resp >= x.presentes)
                          order by (c.turno = 'Tarde'))
                        from clases c
                        cross join lateral (select (select count(*) from asistencia a where a.grupo_id = c.grupo_id and a.fecha = c.fecha
                                                      and a.turno = c.turno and a.marca in ('P', 'T')) as presentes,
                                                   (select count(*) from evaluaciones e where e.clase_id = c.id) as resp) x
                        where c.grupo_id = l.grupo_id and c.fecha = l.fecha
                          and ((c.materia is not null and c.materia <> 'examen') or (c.materia is null and c.dictada_por is not null))), '[]'::json))
  from eval_links l join grupos g on g.id = l.grupo_id where l.token = tk
$$;

-- Guardar una evaluación: anónima (no se registra quién la manda). Cupo por clase = presentes que marcó el profe
-- en la lista (presente o tarde): si la lista dice 12 presentes, la clase recibe como máximo 12 respuestas.
create or replace function public.evaluar(tk text, cid uuid, general int, entendio int, puntual text, dudas text, termino text, comentario text)
returns void language plpgsql security definer set search_path = public as $$
declare l eval_links; c clases; tope int;
begin
  select * into l from eval_links where token = tk;
  if not found then raise exception 'Este link de evaluación no es válido'; end if;
  select * into c from clases where id = cid and grupo_id = l.grupo_id and fecha = l.fecha;
  if not found then raise exception 'Esa clase no corresponde a este link'; end if;
  if not public.eval_abierta(c.fecha, c.turno) then raise exception 'Esta clase todavía no empezó o ya cerró la evaluación'; end if;
  select count(*) into tope from asistencia a where a.grupo_id = c.grupo_id and a.fecha = c.fecha and a.turno = c.turno and a.marca in ('P', 'T');
  if tope = 0 then raise exception 'Todavía no se llamó lista de esta clase: la evaluación se habilita cuando el profe la llama'; end if;
  if (select count(*) from evaluaciones e where e.clase_id = cid) >= tope then raise exception 'Ya respondieron todos los presentes de esta clase'; end if;
  insert into evaluaciones (clase_id, general, entendio, puntual, dudas, termino, comentario)
  values (cid, general, entendio, nullif(puntual, ''), nullif(dudas, ''), nullif(termino, ''), nullif(left(btrim(coalesce(comentario, '')), 600), ''));
end $$;

-- La dirección aprueba o rechaza un turno pedido
create or replace function public.resolver_turno(tid uuid, aprobar boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.es_admin() then raise exception 'Solo la dirección aprueba turnos'; end if;
  update oficina_turnos set estado = case when aprobar then 'asignado' else 'rechazado' end,
         resuelto_por = auth.uid(), resuelto_en = now()
   where id = tid;
  if not found then raise exception 'No existe el turno'; end if;
end $$;

-- Horario del alumno: materia y tema de cada clase de su grupo, sin el profe
create or replace function public.mi_horario(desde date, hasta date)
returns table (fecha date, turno text, materia text, tema text)
language sql stable security definer set search_path = public as $$
  select c.fecha, c.turno, c.materia, c.tema from clases c
  where c.grupo_id = public.mi_grupo() and c.fecha between desde and hasta and coalesce(c.materia, '') <> ''
  order by c.fecha, c.turno
$$;

-- ---------- avisos por notificación (push) ----------------------------
-- Cada celular que activa los avisos queda anotado acá (una fila por celular).
create table if not exists public.push_subs (
  id        uuid primary key default gen_random_uuid(),
  user_id   uuid not null references auth.users(id) on delete cascade,
  endpoint  text not null unique,
  keys      jsonb not null,
  creado    timestamptz not null default now()
);
create index if not exists push_subs_user_idx on public.push_subs(user_id);
-- Cada aviso programado se manda una sola vez (clave "tipo|fecha").
create table if not exists public.push_log (
  clave    text primary key,
  enviado  timestamptz not null default now()
);
alter table public.push_subs enable row level security;
alter table public.push_log  enable row level security;
-- (sin políticas: se usan solo desde las funciones de abajo y desde la función "push" con la clave de servicio)

create or replace function public.mat_nombre(m text) returns text
language sql immutable as $$
  select case m when 'arit' then 'Aritmética' when 'alg' then 'Álgebra' when 'geo' then 'Geometría' when 'trig' then 'Trigonometría'
    when 'calc' then 'Cálculo' when 'fis' then 'Física' when 'examen' then 'Examen' else coalesce(m, '') end
$$;

-- el celular de la persona se anota para recibir avisos (si el celular era de otra cuenta, pasa a esta)
create or replace function public.guardar_push(ep text, k jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Tenés que iniciar sesión'; end if;
  if coalesce(ep, '') !~ '^https://' or coalesce(k->>'p256dh', '') = '' or coalesce(k->>'auth', '') = '' then raise exception 'Suscripción no válida'; end if;
  insert into push_subs (user_id, endpoint, keys) values (auth.uid(), ep, jsonb_build_object('p256dh', k->>'p256dh', 'auth', k->>'auth'))
  on conflict (endpoint) do update set user_id = excluded.user_id, keys = excluded.keys;
end $$;

create or replace function public.quitar_push(ep text) returns void
language sql security definer set search_path = public as $$
  delete from push_subs where endpoint = ep and user_id = auth.uid()
$$;

-- quiénes tienen los avisos activados (solo dirección)
create or replace function public.push_resumen() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_admin() then raise exception 'Solo la dirección ve esto'; end if;
  return json_build_object(
    'profes', (select count(*) from profesores p where p.activo),
    'profes_con', (select count(*) from profesores p where p.activo and exists (select 1 from push_subs s where s.user_id = p.user_id)),
    'profes_sin', coalesce((select json_agg(json_build_object('nombre', p.nombre, 'tel', p.telefono, 'cuenta', p.user_id is not null) order by p.nombre)
                            from profesores p where p.activo and not exists (select 1 from push_subs s where s.user_id = p.user_id)), '[]'::json),
    'alumnos', (select count(*) from alumnos a where a.estado = 'activo' and a.user_id is not null),
    'alumnos_con', (select count(*) from alumnos a where a.estado = 'activo' and exists (select 1 from push_subs s where s.user_id = a.user_id)),
    'oficina', (select count(*) from perfiles pf where pf.rol = 'oficina' and pf.activo),
    'oficina_con', (select count(*) from perfiles pf where pf.rol = 'oficina' and pf.activo and exists (select 1 from push_subs s where s.user_id = pf.id)));
end $$;

-- marca un aviso programado como enviado; devuelve false si ya se había mandado
create or replace function public.push_tomar(k text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  insert into push_log (clave) values (k) on conflict do nothing;
  return found;
end $$;

-- Arma los avisos a mandar (uno por celular). Lo usa la función "push" con la clave de servicio.
--   noche: clases de f (la llama la noche anterior) · manana: clases de f (ese mismo día)
--   publicado: horario de la semana sem · disp: disponibilidad pendiente de la semana siguiente a f (profes y oficina)
--   oficina: turnos de oficina de la semana que empieza el lunes f
-- Qué se manda se configura en Ajustes (config.general.push).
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
                     || case when c.turno = 'Mañana' then '8:00' else '13:30' end, ' · ' order by c.turno = 'Tarde', g.orden, g.nombre) as txt
        from clases c
        join grupos g on g.id = c.grupo_id and g.activo
        join profesores p on p.id = c.profesor_id and p.activo and p.user_id is not null
        where c.fecha = f and coalesce(c.materia, '') not in ('', 'examen')
        group by p.user_id)
      select s.endpoint, s.keys,
        case when tipo = 'noche' then 'Mañana das clase 📚' else 'Hoy das clase ☀️' end,
        case when tipo = 'noche' then dia || ': ' || cl.txt || '. Acordate de llamar lista desde la app.'
             else cl.txt || '. ¡Buena clase! No te olvides de llamar lista.' end
      from cl join push_subs s on s.user_id = cl.user_id;
    end if;
    -- alumnos: las clases de su grupo (sin el nombre del profe)
    if coalesce((cfg->>(case when tipo = 'noche' then 'alNoche' else 'alManana' end))::boolean, true) then
      return query
      with cl as (
        select a.user_id, bool_or(c.materia = 'examen') as ex,
          string_agg(case when c.materia = 'examen' then 'Examen' else public.mat_nombre(c.materia) end
                     || coalesce(' (' || nullif(btrim(c.tema), '') || ')', '') || ' a las ' || case when c.turno = 'Mañana' then '8:00' else '13:30' end,
                     ' · ' order by c.turno = 'Tarde') as txt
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
    return query
      select s.endpoint, s.keys,
        case when actualizado then 'Se actualizó tu horario 📅' else 'Ya está tu horario de la semana 📅' end,
        'Semana del ' || to_char(w.lunes, 'FMDD/FMMM') || ' al ' || to_char(w.lunes + 6, 'FMDD/FMMM') || ': mirá en la app qué materia y qué tema tenés cada día.'
      from alumnos a
      join grupos g on g.id = a.grupo_id and g.activo
      join push_subs s on s.user_id = a.user_id
      where a.estado = 'activo'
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

-- ---------- seguridad por filas (RLS) ---------------------------------
alter table public.perfiles       enable row level security;
alter table public.config         enable row level security;
alter table public.config_privada enable row level security;
alter table public.grupos         enable row level security;
alter table public.alumnos        enable row level security;
alter table public.pagos          enable row level security;
alter table public.asistencia     enable row level security;
alter table public.examenes       enable row level security;
alter table public.notas          enable row level security;
alter table public.profe_grupos   enable row level security;
alter table public.links_inscripcion enable row level security;

-- perfiles
drop policy if exists perfiles_ver on public.perfiles;
create policy perfiles_ver on public.perfiles for select to authenticated
  using (id = auth.uid() or public.es_staff());
drop policy if exists perfiles_editar on public.perfiles;
create policy perfiles_editar on public.perfiles for update to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- config (config_privada no tiene políticas: nadie la lee desde la app)
drop policy if exists config_ver on public.config;
create policy config_ver on public.config for select to authenticated using (true);
drop policy if exists config_escribir on public.config;
create policy config_escribir on public.config for all to authenticated
  using (public.es_staff()) with check (public.es_staff());

-- grupos
drop policy if exists grupos_ver on public.grupos;
create policy grupos_ver on public.grupos for select to authenticated
  using (public.es_staff() or public.da_clase(id) or id = public.mi_grupo());
drop policy if exists grupos_escribir on public.grupos;
create policy grupos_escribir on public.grupos for insert to authenticated with check (public.es_staff());
drop policy if exists grupos_editar on public.grupos;
create policy grupos_editar on public.grupos for update to authenticated
  using (public.es_staff()) with check (public.es_staff());
drop policy if exists grupos_borrar on public.grupos;
create policy grupos_borrar on public.grupos for delete to authenticated using (public.es_admin());

-- alumnos
drop policy if exists alumnos_ver on public.alumnos;
create policy alumnos_ver on public.alumnos for select to authenticated
  using (public.es_staff() or user_id = auth.uid() or (grupo_id is not null and estado = 'activo' and public.da_clase(grupo_id)));
drop policy if exists alumnos_crear on public.alumnos;
create policy alumnos_crear on public.alumnos for insert to authenticated with check (public.es_staff());
drop policy if exists alumnos_editar on public.alumnos;
create policy alumnos_editar on public.alumnos for update to authenticated
  using (public.es_staff()) with check (public.es_staff());
drop policy if exists alumnos_borrar on public.alumnos;
create policy alumnos_borrar on public.alumnos for delete to authenticated using (public.es_admin());

-- pagos
drop policy if exists pagos_ver on public.pagos;
create policy pagos_ver on public.pagos for select to authenticated
  using (public.es_staff() or alumno_id = public.mi_alumno());
drop policy if exists pagos_crear on public.pagos;
create policy pagos_crear on public.pagos for insert to authenticated with check (public.es_staff());
drop policy if exists pagos_editar on public.pagos;
create policy pagos_editar on public.pagos for update to authenticated
  using (public.es_staff()) with check (public.es_staff());
drop policy if exists pagos_borrar on public.pagos;
create policy pagos_borrar on public.pagos for delete to authenticated using (public.es_admin());

-- asistencia
drop policy if exists asistencia_ver on public.asistencia;
create policy asistencia_ver on public.asistencia for select to authenticated
  using (public.es_staff() or public.da_clase(grupo_id) or alumno_id = public.mi_alumno());
-- El profe solo llama lista el mismo día y en sus clases del horario o con cambio pedido (es su firma).
-- La oficina corrige cualquier fecha.
drop policy if exists asistencia_escribir on public.asistencia;
create policy asistencia_escribir on public.asistencia for all to authenticated
  using (public.es_staff() or public.puede_llamar(grupo_id, fecha, turno))
  with check (public.es_staff() or public.puede_llamar(grupo_id, fecha, turno));

-- exámenes
drop policy if exists examenes_ver on public.examenes;
create policy examenes_ver on public.examenes for select to authenticated
  using (public.es_staff() or public.da_clase(grupo_id) or grupo_id = public.mi_grupo() or public.rendi_examen(id));
drop policy if exists examenes_escribir on public.examenes;
create policy examenes_escribir on public.examenes for insert to authenticated
  with check (public.es_staff() or public.da_clase(grupo_id));
drop policy if exists examenes_editar on public.examenes;
create policy examenes_editar on public.examenes for update to authenticated
  using (public.es_staff() or public.da_clase(grupo_id))
  with check (public.es_staff() or public.da_clase(grupo_id));
drop policy if exists examenes_borrar on public.examenes;
create policy examenes_borrar on public.examenes for delete to authenticated using (public.es_admin());

-- notas
drop policy if exists notas_ver on public.notas;
create policy notas_ver on public.notas for select to authenticated
  using (public.es_staff() or alumno_id = public.mi_alumno() or public.examen_de_clase(examen_id));
drop policy if exists notas_escribir on public.notas;
create policy notas_escribir on public.notas for all to authenticated
  using (public.es_staff() or public.examen_de_clase(examen_id))
  with check (public.es_staff() or public.examen_de_clase(examen_id));

-- profe_grupos
drop policy if exists profe_grupos_ver on public.profe_grupos;
create policy profe_grupos_ver on public.profe_grupos for select to authenticated
  using (public.es_staff() or profe_id = auth.uid());
drop policy if exists profe_grupos_escribir on public.profe_grupos;
create policy profe_grupos_escribir on public.profe_grupos for all to authenticated
  using (public.es_staff()) with check (public.es_staff());

-- links de inscripción (solo la oficina; borrar solo la dirección; el alumno usa info_link / usar_link)
drop policy if exists links_staff on public.links_inscripcion;
create policy links_staff on public.links_inscripcion for select to authenticated using (public.es_staff());
drop policy if exists links_crear on public.links_inscripcion;
create policy links_crear on public.links_inscripcion for insert to authenticated with check (public.es_staff());
drop policy if exists links_editar on public.links_inscripcion;
create policy links_editar on public.links_inscripcion for update to authenticated
  using (public.es_staff()) with check (public.es_staff());
drop policy if exists links_borrar on public.links_inscripcion;
create policy links_borrar on public.links_inscripcion for delete to authenticated using (public.es_admin());

-- horario
alter table public.profesores          enable row level security;
alter table public.profesores_puntajes enable row level security;
alter table public.semanas             enable row level security;
alter table public.disponibilidad      enable row level security;
alter table public.materias_semana     enable row level security;
alter table public.horarios            enable row level security;
alter table public.clases              enable row level security;

-- plantel: la oficina ve nombres y teléfonos; cada profe ve su fila; solo la dirección edita
drop policy if exists profesores_ver on public.profesores;
create policy profesores_ver on public.profesores for select to authenticated
  using (public.es_staff() or user_id = auth.uid());
drop policy if exists profesores_admin on public.profesores;
create policy profesores_admin on public.profesores for all to authenticated
  using (public.es_admin()) with check (public.es_admin());
-- puntajes y monto por clase: solo la dirección
drop policy if exists puntajes_admin on public.profesores_puntajes;
create policy puntajes_admin on public.profesores_puntajes for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

drop policy if exists semanas_ver on public.semanas;
create policy semanas_ver on public.semanas for select to authenticated
  using (public.es_staff() or public.mi_profesor() is not null);
drop policy if exists semanas_admin on public.semanas;
create policy semanas_admin on public.semanas for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- disponibilidad: cada profe la suya y solo con la carga abierta; la dirección todo
drop policy if exists disp_ver on public.disponibilidad;
create policy disp_ver on public.disponibilidad for select to authenticated
  using (public.es_admin() or profesor_id = public.mi_profesor());
drop policy if exists disp_admin on public.disponibilidad;
create policy disp_admin on public.disponibilidad for all to authenticated
  using (public.es_admin()) with check (public.es_admin());
drop policy if exists disp_profe_crear on public.disponibilidad;
create policy disp_profe_crear on public.disponibilidad for insert to authenticated
  with check (profesor_id = public.mi_profesor() and public.carga_abierta(semana_id));
drop policy if exists disp_profe_editar on public.disponibilidad;
create policy disp_profe_editar on public.disponibilidad for update to authenticated
  using (profesor_id = public.mi_profesor() and public.carga_abierta(semana_id))
  with check (profesor_id = public.mi_profesor() and public.carga_abierta(semana_id));

-- materias de la semana y borradores: solo la dirección
drop policy if exists materias_admin on public.materias_semana;
create policy materias_admin on public.materias_semana for all to authenticated
  using (public.es_admin()) with check (public.es_admin());
drop policy if exists horarios_admin on public.horarios;
create policy horarios_admin on public.horarios for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- clases publicadas: la oficina las ve; el profe ve las suyas (y las que anotó); el alumno usa mi_horario (sin el nombre del profe)
drop policy if exists clases_ver on public.clases;
create policy clases_ver on public.clases for select to authenticated
  using (public.es_staff() or nota_por = auth.uid() or (public.mi_profesor() is not null and (profesor_id = public.mi_profesor() or dictada_por = public.mi_profesor())));
drop policy if exists clases_admin on public.clases;
create policy clases_admin on public.clases for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- pedidos de cambio: la oficina y la dirección los ven; cada profe los suyos; se crean y resuelven por RPC
alter table public.cambios        enable row level security;
alter table public.oficina_disp   enable row level security;
alter table public.oficina_turnos enable row level security;
alter table public.oficina_montos enable row level security;
drop policy if exists cambios_ver on public.cambios;
create policy cambios_ver on public.cambios for select to authenticated
  using (public.es_staff() or profesor_id = public.mi_profesor());
drop policy if exists cambios_admin on public.cambios;
create policy cambios_admin on public.cambios for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- turnos de oficina: la oficina ve todos los turnos (para coordinarse); arma y borra solo la dirección;
-- marcar y pedir turnos va por RPC
drop policy if exists oturnos_ver on public.oficina_turnos;
create policy oturnos_ver on public.oficina_turnos for select to authenticated using (public.es_staff());
drop policy if exists oturnos_admin on public.oficina_turnos;
create policy oturnos_admin on public.oficina_turnos for all to authenticated
  using (public.es_admin()) with check (public.es_admin());
-- disponibilidad de la oficina: cada uno la suya con la carga abierta (mismo plazo que los profes)
drop policy if exists odisp_ver on public.oficina_disp;
create policy odisp_ver on public.oficina_disp for select to authenticated
  using (public.es_admin() or (user_id = auth.uid() and public.es_oficina()));
drop policy if exists odisp_admin on public.oficina_disp;
create policy odisp_admin on public.oficina_disp for all to authenticated
  using (public.es_admin()) with check (public.es_admin());
drop policy if exists odisp_crear on public.oficina_disp;
create policy odisp_crear on public.oficina_disp for insert to authenticated
  with check (user_id = auth.uid() and public.es_oficina() and public.carga_abierta(semana_id));
drop policy if exists odisp_editar on public.oficina_disp;
create policy odisp_editar on public.oficina_disp for update to authenticated
  using (user_id = auth.uid() and public.es_oficina() and public.carga_abierta(semana_id))
  with check (user_id = auth.uid() and public.es_oficina() and public.carga_abierta(semana_id));
drop policy if exists omontos_admin on public.oficina_montos;
create policy omontos_admin on public.oficina_montos for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- evaluaciones: solo la dirección ve los resultados; nadie puede escribir directo (solo por evaluar())
alter table public.eval_links   enable row level security;
alter table public.evaluaciones enable row level security;
drop policy if exists elinks_ver on public.eval_links;
create policy elinks_ver on public.eval_links for select to authenticated using (public.es_staff());
drop policy if exists eval_ver on public.evaluaciones;
create policy eval_ver on public.evaluaciones for select to authenticated using (public.es_admin());

-- ---------- actualización en vivo (Supabase Realtime) -------------------
-- La app se entera de los cambios sin recargar; Realtime respeta los permisos de cada uno.
-- Las evaluaciones anónimas NO se publican.
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['asistencia', 'clases', 'cambios', 'oficina_turnos', 'oficina_disp', 'pagos', 'alumnos', 'grupos',
                             'examenes', 'notas', 'disponibilidad', 'semanas', 'materias_semana', 'horarios', 'profesores',
                             'profesores_puntajes', 'perfiles', 'config', 'links_inscripcion'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;

-- ---------- permisos de tablas para el rol de la API --------------------
revoke all on all tables in schema public from anon;
grant select, insert, update, delete on public.perfiles, public.config, public.grupos, public.alumnos,
  public.pagos, public.asistencia, public.examenes, public.notas, public.profe_grupos, public.links_inscripcion,
  public.profesores, public.profesores_puntajes, public.semanas, public.disponibilidad, public.materias_semana,
  public.horarios, public.clases, public.cambios, public.oficina_disp, public.oficina_turnos, public.oficina_montos to authenticated;
grant select on public.eval_links, public.evaluaciones to authenticated;
revoke all on public.config_privada from authenticated;
grant usage on sequence public.recibo_seq to authenticated;
grant execute on function public.guardar_mi_ficha(jsonb), public.mis_resultados(),
  public.mi_rol(), public.es_staff(), public.es_admin(), public.da_clase(uuid), public.mi_alumno(), public.mi_grupo(),
  public.examen_de_clase(uuid), public.rendi_examen(uuid),
  public.hoy_py(), public.mi_profesor(), public.carga_abierta(uuid), public.abrir_semana(date),
  public.publicar_horario(uuid), public.mi_horario(date, date), public.anotar_clase(uuid, date, text, text, jsonb),
  public.puede_llamar(uuid, date, text), public.es_oficina(), public.grupos_lista(), public.info_clase(uuid, date, text),
  public.pedir_cambio(uuid, date, text, text), public.resolver_cambio(uuid, boolean),
  public.marcar_turno(uuid), public.pedir_turno(date, text, text), public.resolver_turno(uuid, boolean),
  public.borrar_profe(uuid), public.vincular_profe(uuid, uuid), public.link_evaluacion(uuid, date), public.clases_hoy(),
  public.despublicar_horario(uuid), public.guardar_push(text, jsonb), public.quitar_push(text), public.push_resumen()
  to authenticated;
-- la evaluación se responde sin cuenta (link público)
grant execute on function public.eval_info(text), public.evaluar(text, uuid, int, int, text, text, text, text) to anon, authenticated;
revoke execute on function public.guardar_mi_ficha(jsonb), public.mis_resultados(), public.usar_link(text),
  public.abrir_semana(date), public.publicar_horario(uuid), public.mi_horario(date, date), public.mi_profesor(),
  public.carga_abierta(uuid), public.anotar_clase(uuid, date, text, text, jsonb),
  public.puede_llamar(uuid, date, text), public.es_oficina(), public.grupos_lista(), public.info_clase(uuid, date, text),
  public.pedir_cambio(uuid, date, text, text), public.resolver_cambio(uuid, boolean),
  public.marcar_turno(uuid), public.pedir_turno(date, text, text), public.resolver_turno(uuid, boolean),
  public.borrar_profe(uuid), public.vincular_profe(uuid, uuid), public.vincular_cuenta_profe(),
  public.link_evaluacion(uuid, date), public.eval_abierta(date, text), public.clases_hoy(),
  public.despublicar_horario(uuid), public.guardar_push(text, jsonb), public.quitar_push(text), public.push_resumen() from public, anon;
-- los avisos programados los arma solo la función "push" (clave de servicio)
revoke execute on function public.push_tomar(text), public.push_mensajes(text, date, uuid, boolean) from public, anon, authenticated;
grant execute on function public.push_tomar(text), public.push_mensajes(text, date, uuid, boolean) to service_role;
revoke all on public.push_subs, public.push_log from anon, authenticated;
grant execute on function public.info_link(text) to anon, authenticated;
grant execute on function public.usar_link(text) to authenticated;

-- ---------- datos iniciales --------------------------------------------
-- Correo(s) de la dirección: entran con rol admin la primera vez que se crean.
insert into public.config_privada (clave, valor)
values ('admins', '["informacion@vibe.com.py"]'::jsonb)
on conflict (clave) do nothing;

insert into public.config (clave, valor)
values ('general', '{"nombre":"Cursillo VIBE","dir":"Coronel Oviedo - Paraguay","tel":"+595 994 214 571"}'::jsonb)
on conflict (clave) do nothing;

-- Profes del plantel que ya tenían cuenta: se vinculan por correo y pasan a rol profe
update public.profesores pr set user_id = u.id
  from auth.users u where lower(u.email) = lower(pr.email) and pr.user_id is null;
update public.perfiles p set rol = 'profe'
  from public.profesores pr where pr.user_id = p.id and pr.activo and p.rol = 'alumno';

-- =====================================================================
--  Tareas de la oficina / librería y registro de actividad (15/11/2026)
--  Se puede volver a correr. También está al final de schema.sql.
-- =====================================================================

-- ---------- tareas ----------------------------------------------------
-- Lo que hay que hacer en la oficina y la librería (imprimir, fotocopias, compras, recordarle algo a Guido…).
-- Las anotan la dirección o la oficina; cualquiera de la oficina las marca como hechas; solo la dirección borra.
create table if not exists public.tareas (
  id           uuid primary key default gen_random_uuid(),
  titulo       text not null check (length(btrim(titulo)) between 1 and 200),
  detalle      text check (detalle is null or length(detalle) <= 2000),
  categoria    text not null default 'oficina' check (categoria in ('oficina','libreria','compras','recordar')),
  urgente      boolean not null default false,
  vence        date,
  para         uuid references auth.users(id) on delete set null,   -- null = cualquiera de la oficina
  hecha        boolean not null default false,
  hecha_por    uuid references auth.users(id) on delete set null,
  hecha_en     timestamptz,
  nota_cierre  text check (nota_cierre is null or length(nota_cierre) <= 1000),
  creado_por   uuid references auth.users(id) on delete set null,
  creado       timestamptz not null default now(),
  editado_por  uuid references auth.users(id) on delete set null,
  editado      timestamptz
);
create index if not exists tareas_estado_idx on public.tareas(hecha, hecha_en);

-- quién la anotó, quién la hizo y cuándo lo pone la base (no se puede falsear desde la app)
create or replace function public.tareas_sellar() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- cambios del sistema (sin usuario): se aceptan tal cual. Así, si se borra una cuenta, la base puede dejar en blanco quién anotó o hizo la tarea.
  if auth.uid() is null then return new; end if;
  if tg_op = 'INSERT' then
    new.creado_por := auth.uid(); new.creado := now(); new.editado_por := null; new.editado := null;
    if new.hecha then new.hecha_por := auth.uid(); new.hecha_en := now(); else new.hecha_por := null; new.hecha_en := null; new.nota_cierre := null; end if;
  else
    new.creado_por := old.creado_por; new.creado := old.creado;
    if new.hecha and not old.hecha then new.hecha_por := auth.uid(); new.hecha_en := now();
    elsif not new.hecha then new.hecha_por := null; new.hecha_en := null; new.nota_cierre := null;
    else new.hecha_por := old.hecha_por; new.hecha_en := old.hecha_en; end if;
    if (new.titulo, new.detalle, new.categoria, new.urgente, new.vence, new.para)
       is distinct from (old.titulo, old.detalle, old.categoria, old.urgente, old.vence, old.para) then
      new.editado_por := auth.uid(); new.editado := now();
    else new.editado_por := old.editado_por; new.editado := old.editado; end if;
  end if;
  return new;
end $$;
drop trigger if exists tareas_sellar on public.tareas;
create trigger tareas_sellar before insert or update on public.tareas for each row execute function public.tareas_sellar();

alter table public.tareas enable row level security;
drop policy if exists tareas_ver on public.tareas;
create policy tareas_ver on public.tareas for select to authenticated using (public.es_staff());
drop policy if exists tareas_crear on public.tareas;
create policy tareas_crear on public.tareas for insert to authenticated with check (public.es_staff());
drop policy if exists tareas_editar on public.tareas;
create policy tareas_editar on public.tareas for update to authenticated using (public.es_staff()) with check (public.es_staff());
drop policy if exists tareas_borrar on public.tareas;
create policy tareas_borrar on public.tareas for delete to authenticated using (public.es_admin());
grant select, insert, update, delete on public.tareas to authenticated;
revoke all on public.tareas from anon;

-- ---------- registro de actividad --------------------------------------
-- Cada cambio que hace alguien con su cuenta queda anotado: quién, cuándo, qué y qué cambió (antes → después).
-- Solo lo ve la dirección. Nadie lo puede editar ni borrar desde la app (ni la dirección).
-- Las listas y las notas se agrupan: una fila por lista / examen y persona (marcas de un mismo rato).
create table if not exists public.actividad (
  id         bigint generated always as identity primary key,
  cuando     timestamptz not null default now(),
  hasta      timestamptz,
  user_id    uuid,
  quien      text,
  rol        text,
  tabla      text not null,
  accion     text not null check (accion in ('crear','editar','borrar')),
  clave      text,
  alumno_id  uuid,
  resumen    text not null,
  cambios    jsonb not null default '{}'::jsonb
);
create index if not exists actividad_cuando_idx on public.actividad(cuando desc);
create index if not exists actividad_user_idx on public.actividad(user_id, cuando desc);
create index if not exists actividad_alumno_idx on public.actividad(alumno_id, cuando desc);
create index if not exists actividad_grupo_idx on public.actividad(tabla, clave, user_id, id desc);

alter table public.actividad enable row level security;
drop policy if exists actividad_ver on public.actividad;
create policy actividad_ver on public.actividad for select to authenticated using (public.es_admin());
revoke all on public.actividad from anon, authenticated;
grant select on public.actividad to authenticated;

-- nombre legible de un valor (ids → nombres)
create or replace function public.act_valor(col text, v jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s text := v #>> '{}'; x text;
begin
  if v is null or jsonb_typeof(v) = 'null' then return null; end if;
  if s !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return v; end if;
  x := case col
    when 'grupo_id' then (select nombre from grupos where id = s::uuid)
    when 'alumno_id' then (select btrim(nombre || ' ' || apellido) from alumnos where id = s::uuid)
    when 'user_id' then (select coalesce(nullif(nombre, ''), email) from perfiles where id = s::uuid)
    when 'para' then (select coalesce(nullif(nombre, ''), email) from perfiles where id = s::uuid)
    when 'profe_id' then (select coalesce(nullif(nombre, ''), email) from perfiles where id = s::uuid)
    when 'profesor_id' then (select nombre from profesores where id = s::uuid)
    when 'profe_antes' then (select nombre from profesores where id = s::uuid)
    when 'link_id' then (select titulo from links_inscripcion where id = s::uuid)
    when 'examen_id' then (select nombre from examenes where id = s::uuid)
    when 'semana_id' then (select 'semana del ' || to_char(lunes, 'DD/MM') from semanas where id = s::uuid)
    else null end;
  return to_jsonb(coalesce(x, s));
end $$;

create or replace function public.act_gs(m numeric) returns text
language sql immutable as $$ select 'Gs. ' || replace(to_char(coalesce(m, 0), 'FM999,999,999,999'), ',', '.') $$;

create or replace function public.actividad_anotar() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  t text := tg_table_name;
  o jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  n jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  r jsonb;
  acc text := case tg_op when 'INSERT' then 'crear' when 'UPDATE' then 'editar' else 'borrar' end;
  ign text[] := array['id', 'creado', 'act', 'por', 'registrado_por', 'nro', 'ficha_fecha', 'aviso_enviado', 'resuelto_por', 'resuelto_en',
                      'hecha_por', 'hecha_en', 'creado_por', 'editado_por', 'editado', 'enviado_en', 'actualizado', 'generado', 'clave'];
  lbl jsonb := '{
    "nombre":"Nombre","apellido":"Apellido","ci":"Cédula","fecha_nac":"Fecha de nacimiento","tel":"Teléfono","ciudad":"Ciudad",
    "colegio":"Colegio","encargado":"Encargado","encargado_tel":"Tel. del encargado","programa":"Curso","ficha":"Ficha",
    "ficha_completa":"Ficha completa","grupo_id":"Grupo","estado":"Estado","descuento":"Descuento %","cuota_especial":"Cuota especial",
    "mat_exonerada":"Matrícula exonerada","obs":"Observaciones","email":"Correo","user_id":"Persona","link_id":"Link de inscripción",
    "alumno_id":"Alumno","item":"Ítem","concepto":"Concepto","monto":"Monto","fecha":"Fecha","metodo":"Forma de pago",
    "horario":"Horario","inicio":"Inicio","fin":"Fin","activo":"Activo","plan":"Plan de pagos","dias":"Días","prioridad":"Prioridad",
    "orden":"Orden","descripcion":"Descripción","materia":"Materia","maximo":"Puntaje máximo","codigo":"Código","titulo":"Título",
    "turno":"Turno","motivo":"Motivo","marcado_en":"Marcado","detalle":"Detalle","categoria":"Categoría","urgente":"Urgente",
    "vence":"Fecha límite","para":"Para","hecha":"Hecha","nota_cierre":"Nota","rol":"Rol","profesor_id":"Profe","profe_antes":"Profe antes",
    "monto_turno":"Pago por turno","valor":"Ajustes","enviado":"Enviada","semana_id":"Semana","tema":"Tema","nota":"Nota","marca":"Marca"}';
  k text; k2 text; vo jsonb; vn jsonb; ch jsonb := '{}'::jsonb; campos text;
  quien text; mirol text; nom text; res text; al uuid; cl text; prev bigint; nomal text; g text; f text;
begin
  if uid is null then return null; end if;   -- cambios de la base o del sistema: no se anotan
  select coalesce(nullif(p.nombre, ''), p.email), p.rol into quien, mirol from perfiles p where p.id = uid;
  r := coalesce(n, o);

  -- listas y notas: una fila por lista / examen y persona, se van sumando las marcas de ese rato
  if t in ('asistencia', 'notas') then
    k := case t when 'asistencia' then 'marca' else 'nota' end;
    vo := case when o is not null then o -> k end; vn := case when n is not null then n -> k end;
    if tg_op = 'UPDATE' and vo is not distinct from vn then return null; end if;
    al := (r ->> 'alumno_id')::uuid;
    nomal := coalesce((select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = al), al::text);
    cl := case t when 'asistencia' then (r ->> 'grupo_id') || '|' || (r ->> 'fecha') || '|' || coalesce(r ->> 'turno', 'Mañana') else r ->> 'examen_id' end;
    select a.id into prev from actividad a
      where a.tabla = t and a.clave = cl and a.user_id = uid and (a.accion = 'borrar') = (tg_op = 'DELETE')
        and coalesce(a.hasta, a.cuando) > now() - interval '20 minutes'
      order by a.id desc limit 1;
    if prev is null then
      insert into actividad (user_id, quien, rol, tabla, accion, clave, resumen, cambios, hasta)
      values (uid, quien, mirol, t, acc, cl, '…', jsonb_build_object(nomal, jsonb_build_array(vo, vn)), now()) returning id into prev;
    else
      update actividad a set hasta = now(),
        cambios = case when a.cambios ? nomal then jsonb_set(a.cambios, array[nomal], jsonb_build_array(a.cambios -> nomal -> 0, vn))
                       else a.cambios || jsonb_build_object(nomal, jsonb_build_array(vo, vn)) end
      where a.id = prev;
    end if;
    if t = 'asistencia' then
      g := (select nombre from grupos where id = (r ->> 'grupo_id')::uuid);
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Llamó lista de ' when 'editar' then 'Corrigió la lista de ' else 'Borró la lista de ' end)
        || coalesce(g, 'un grupo') || ' · ' || to_char((r ->> 'fecha')::date, 'DD/MM') || ' ' || lower(coalesce(r ->> 'turno', 'Mañana')) || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
        || coalesce(' (' || (select string_agg(c || ' ' || m, ' · ' order by array_position(array['P','T','A','J'], m))
                             from (select v -> 1 ->> 0 as m, count(*) as c from jsonb_each(a.cambios) e(kk, v) where v -> 1 ->> 0 is not null group by 1) s) || ')', '')
      where a.id = prev;
    else
      select e.nombre, gg.nombre into nom, g from examenes e left join grupos gg on gg.id = e.grupo_id where e.id = (r ->> 'examen_id')::uuid;
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Cargó notas de ' when 'editar' then 'Corrigió notas de ' else 'Borró notas de ' end)
        || coalesce(nom, 'un examen') || coalesce(' (' || g || ')', '') || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
      where a.id = prev;
    end if;
    return null;
  end if;

  -- qué cambió
  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(n) loop
      continue when k = any(ign);
      vo := o -> k; vn := n -> k;
      continue when vo is not distinct from vn;
      if jsonb_typeof(vo) = 'object' and jsonb_typeof(vn) = 'object' then
        for k2 in select x from (select jsonb_object_keys(vo) x union select jsonb_object_keys(vn)) s loop
          if (vo -> k2) is distinct from (vn -> k2) then ch := ch || jsonb_build_object(k || '.' || k2, jsonb_build_array(vo -> k2, vn -> k2)); end if;
        end loop;
      else
        ch := ch || jsonb_build_object(k, jsonb_build_array(public.act_valor(k, vo), public.act_valor(k, vn)));
      end if;
    end loop;
    if ch = '{}'::jsonb then return null; end if;
  else
    for k in select jsonb_object_keys(r) loop
      continue when k = any(ign) or jsonb_typeof(r -> k) in ('null', 'object', 'array') or r ->> k = '';
      continue when jsonb_typeof(r -> k) = 'boolean' and r ->> k = 'false';
      continue when t = 'alumnos' and k = 'descuento' and r ->> k = '0';
      ch := ch || jsonb_build_object(k, case when tg_op = 'INSERT' then jsonb_build_array(null, public.act_valor(k, r -> k))
                                             else jsonb_build_array(public.act_valor(k, r -> k), null) end);
    end loop;
  end if;
  select string_agg(coalesce(lbl ->> split_part(x, '.', 1), split_part(x, '.', 1))
                    || case when position('.' in x) > 0 and split_part(x, '.', 1) <> 'valor' then ' ' || split_part(x, '.', 2)
                            when split_part(x, '.', 1) = 'valor' then '' else '' end, ', ')
    into campos from (select distinct case when split_part(x0, '.', 1) = 'valor' then split_part(x0, '.', 2) else x0 end as x
                      from jsonb_object_keys(ch) x0) s;

  -- de quién / de qué se trata
  nom := case t
    when 'alumnos' then coalesce(nullif(btrim(coalesce(r ->> 'nombre', '') || ' ' || coalesce(r ->> 'apellido', '')), ''), r ->> 'email')
    when 'pagos' then (select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = (r ->> 'alumno_id')::uuid)
    when 'grupos' then r ->> 'nombre'
    when 'examenes' then r ->> 'nombre'
    when 'links_inscripcion' then r ->> 'titulo'
    when 'tareas' then r ->> 'titulo'
    when 'perfiles' then coalesce(nullif(r ->> 'nombre', ''), r ->> 'email')
    when 'profesores' then r ->> 'nombre'
    when 'disponibilidad' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    when 'cambios' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    else (select coalesce(nullif(nombre, ''), email) from perfiles where id = nullif(r ->> 'user_id', '')::uuid) end;
  nom := coalesce(nom, '—');
  al := case t when 'alumnos' then (r ->> 'id')::uuid when 'pagos' then (r ->> 'alumno_id')::uuid end;
  f := case when r ? 'fecha' then to_char((r ->> 'fecha')::date, 'DD/MM') end;
  g := case when r ? 'grupo_id' then (select nombre from grupos where id = nullif(r ->> 'grupo_id', '')::uuid) end;

  res := case t
    when 'alumnos' then case
      when acc = 'crear' then 'Alumno nuevo: ' || nom
      when acc = 'borrar' then 'Borró al alumno ' || nom
      when ch ? 'estado' and n ->> 'estado' = 'baja' then 'Dio de baja a ' || nom
      when ch ? 'estado' and o ->> 'estado' = 'baja' then 'Volvió a activar a ' || nom
      when ch ? 'grupo_id' and o ->> 'grupo_id' is null then 'Asignó a ' || nom || ' al grupo ' || coalesce(g, '—')
      when ch ? 'grupo_id' then 'Cambió de grupo a ' || nom || ': ' || coalesce(ch -> 'grupo_id' ->> 0, '—') || ' → ' || coalesce(g, '—')
      else 'Editó a ' || nom || ' (' || campos || ')' end
    when 'pagos' then case acc
      when 'crear' then 'Cobró ' || act_gs((r ->> 'monto')::numeric) || ' a ' || nom || ' · ' || coalesce(r ->> 'concepto', '') || ' · ' || coalesce(r ->> 'metodo', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
      when 'borrar' then 'Anuló el pago de ' || nom || ': ' || act_gs((r ->> 'monto')::numeric) || ' · ' || coalesce(r ->> 'concepto', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
      else 'Editó el pago de ' || nom || ' (recibo N° ' || coalesce(r ->> 'nro', '') || '): ' || campos end
    when 'examenes' then case acc when 'crear' then 'Creó el examen ' || nom || coalesce(' (' || g || ')', '')
      when 'borrar' then 'Borró el examen ' || nom || coalesce(' (' || g || ')', '') else 'Editó el examen ' || nom || ': ' || campos end
    when 'grupos' then case acc when 'crear' then 'Creó el grupo ' || nom when 'borrar' then 'Borró el grupo ' || nom else 'Editó el grupo ' || nom || ': ' || campos end
    when 'links_inscripcion' then case acc when 'crear' then 'Creó el link de inscripción ' || nom when 'borrar' then 'Borró el link de inscripción ' || nom
      else 'Editó el link de inscripción ' || nom || ': ' || campos end
    when 'oficina_turnos' then case
      when acc = 'crear' and r ->> 'estado' = 'pendiente' and (r ->> 'user_id')::uuid = uid then 'Pidió el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'crear' then 'Asignó a ' || nom || ' el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'borrar' then 'Quitó a ' || nom || ' del turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null and (r ->> 'user_id')::uuid = uid then 'Marcó su turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null then 'Marcó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'asignado' then 'Aprobó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      else 'Editó el turno de ' || nom || ' (' || f || '): ' || campos end
    when 'tareas' then case
      when acc = 'crear' then 'Anotó la tarea: ' || nom
      when acc = 'borrar' then 'Borró la tarea: ' || nom
      when ch ? 'hecha' and (n ->> 'hecha')::boolean then 'Hizo la tarea: ' || nom
      when ch ? 'hecha' then 'Volvió a abrir la tarea: ' || nom
      else 'Editó la tarea ' || nom || ' (' || campos || ')' end
    when 'cambios' then case
      when acc = 'crear' then 'Pidió cambio de clase: ' || coalesce(g, '') || ' · ' || coalesce(f, '') || ' ' || lower(coalesce(r ->> 'turno', ''))
      when acc = 'borrar' then 'Borró el pedido de cambio de ' || nom
      when ch ? 'estado' and n ->> 'estado' = 'aprobado' then 'Aprobó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      else 'Editó el pedido de cambio de ' || nom || ': ' || campos end
    when 'perfiles' then case
      when acc = 'crear' then 'Creó la cuenta de ' || nom
      when acc = 'borrar' then 'Borró la cuenta de ' || nom
      when ch ? 'rol' then 'Cambió el rol de ' || nom || ': ' || coalesce(o ->> 'rol', '') || ' → ' || coalesce(n ->> 'rol', '')
      when ch ? 'activo' and not (n ->> 'activo')::boolean then 'Quitó el acceso a ' || nom
      when ch ? 'activo' then 'Devolvió el acceso a ' || nom
      else 'Editó la cuenta de ' || nom || ': ' || campos end
    when 'profesores' then case acc when 'crear' then 'Sumó al profe ' || nom || ' al plantel' when 'borrar' then 'Borró al profe ' || nom || ' del plantel'
      else 'Editó al profe ' || nom || ': ' || campos end
    when 'disponibilidad' then case
      when (select user_id from profesores where id = (r ->> 'profesor_id')::uuid) = uid then 'Cargó su disponibilidad (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'oficina_disp' then case
      when (r ->> 'user_id')::uuid = uid then 'Cargó su disponibilidad de oficina (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de oficina de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'oficina_montos' then 'Cambió el pago por turno de ' || nom
    when 'config' then 'Cambió los ajustes: ' || coalesce(campos, '')
    else initcap(acc) || ' en ' || t end;

  insert into actividad (user_id, quien, rol, tabla, accion, clave, alumno_id, resumen, cambios)
  values (uid, quien, mirol, t, acc, coalesce(r ->> 'id', r ->> 'clave', r ->> 'user_id'), al, coalesce(res, initcap(acc) || ' en ' || t), ch);
  return null;
exception when others then
  -- el registro nunca debe trabar el trabajo de nadie
  raise warning 'actividad_anotar(%): %', t, sqlerrm;
  return null;
end $$;

do $$
declare t text;
begin
  foreach t in array array['alumnos', 'pagos', 'asistencia', 'notas', 'examenes', 'grupos', 'links_inscripcion', 'oficina_turnos',
                           'tareas', 'cambios', 'perfiles', 'profesores', 'disponibilidad', 'oficina_disp', 'oficina_montos', 'config'] loop
    execute format('drop trigger if exists zz_actividad on public.%I', t);
    execute format('create trigger zz_actividad after insert or update or delete on public.%I for each row execute function public.actividad_anotar()', t);
  end loop;
end $$;

revoke execute on function public.actividad_anotar(), public.tareas_sellar(), public.act_valor(text, jsonb) from public, anon, authenticated;

-- en vivo: las tres de la oficina ven las tareas al instante; la dirección, la actividad
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['tareas', 'actividad'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;

-- =====================================================================
--  Entrada y salida (oficina y profes) + caja chica de la oficina (16/11/2026)
--  Se puede volver a correr. También está al final de schema.sql.
-- =====================================================================

-- hora de Paraguay (UTC-3 todo el año) ↔ timestamptz
create or replace function public.ts_py(f date, h time) returns timestamptz
language sql immutable as $$ select ((f + h) + interval '3 hours') at time zone 'UTC' $$;
create or replace function public.hora_py(t timestamptz) returns text
language sql immutable as $$ select to_char(t at time zone 'UTC' - interval '3 hours', 'FMHH24:MI') $$;

-- ---------- entrada y salida -------------------------------------------
-- Una fila por persona, día y turno. La oficina marca en sus turnos (Mañana, Tarde, Noche);
-- los profes en los turnos en que tienen clase (Mañana, Tarde).
-- Si alguien se olvida o marca mal, corrige la hora (hasta 7 días atrás): queda a la vista que se corrigió,
-- la hora original del botón y el motivo. La dirección corrige o borra cualquiera.
create table if not exists public.marcaciones (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references public.perfiles(id) on delete cascade,
  fecha           date not null,
  turno           text not null check (turno in ('Mañana','Tarde','Noche')),
  entrada         timestamptz,
  salida          timestamptz,
  entrada_marcada timestamptz,      -- cuándo tocó "Marcar entrada" (null si la cargó después)
  salida_marcada  timestamptz,
  corregido_por   uuid references auth.users(id) on delete set null,
  corregido_en    timestamptz,
  motivo          text check (motivo is null or length(motivo) <= 300),
  creado          timestamptz not null default now(),
  unique (user_id, fecha, turno),
  constraint marcaciones_orden check (salida is null or (entrada is not null and salida > entrada))
);
create index if not exists marcaciones_fecha_idx on public.marcaciones(fecha);

-- ¿Esa persona tiene ese día y turno algo que marcar? (turno de oficina o clase en el horario / cambio pedido)
create or replace function public.debe_marcar(uid uuid, f date, t text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from perfiles p where p.id = uid and p.activo and (
      (p.rol = 'oficina' and exists (select 1 from oficina_turnos o
                                     where o.user_id = uid and o.fecha = f and o.turno = t and o.estado <> 'rechazado'))
   or (p.rol = 'profe' and (
          exists (select 1 from clases c join profesores pr on pr.id = c.profesor_id or pr.id = c.dictada_por
                  where pr.user_id = uid and c.fecha = f and c.turno = t)
       or exists (select 1 from cambios x join profesores pr on pr.id = x.profesor_id
                  where pr.user_id = uid and x.fecha = f and x.turno = t and x.estado <> 'rechazado')))))
$$;

create or replace function public.turno_txt(t text) returns text
language sql immutable as $$ select case t when 'Mañana' then 'a la mañana' when 'Tarde' then 'a la tarde' else 'a la noche' end $$;

-- Marcar entrada o salida AHORA (botón). La entrada de la oficina también marca el turno (cuenta para el pago).
create or replace function public.marcar_hora(t text, tipo text) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); f date := public.hoy_py(); m marcaciones; ahora timestamptz := now();
begin
  if uid is null then raise exception 'Iniciá sesión de nuevo'; end if;
  if tipo not in ('entrada', 'salida') then raise exception 'Tipo no válido'; end if;
  if t not in ('Mañana', 'Tarde', 'Noche') then raise exception 'Turno no válido'; end if;
  if not public.debe_marcar(uid, f, t) then
    raise exception 'Hoy no tenés % % en el horario', case when public.mi_rol() = 'profe' then 'clase' else 'turno' end, public.turno_txt(t);
  end if;
  select * into m from marcaciones where user_id = uid and fecha = f and turno = t for update;
  if tipo = 'entrada' then
    if m.entrada is not null then raise exception 'Ya marcaste tu entrada a las %. Si está mal, tocá Corregir.', public.hora_py(m.entrada); end if;
    insert into marcaciones (user_id, fecha, turno, entrada, entrada_marcada) values (uid, f, t, ahora, ahora)
    on conflict (user_id, fecha, turno) do update set entrada = excluded.entrada, entrada_marcada = excluded.entrada_marcada;
    update oficina_turnos set marcado_en = coalesce(marcado_en, ahora)
     where user_id = uid and fecha = f and turno = t and estado <> 'rechazado' and marcado_en is null;
  else
    if m.entrada is null then raise exception 'Primero marcá tu entrada. Si te olvidaste, cargala con Corregir.'; end if;
    if m.salida is not null then raise exception 'Ya marcaste tu salida a las %. Si está mal, tocá Corregir.', public.hora_py(m.salida); end if;
    update marcaciones set salida = ahora, salida_marcada = ahora where id = m.id;
  end if;
  return ahora;
end $$;

-- Corregir o cargar las horas de un día (la persona: hasta 7 días atrás; la dirección: cualquiera).
create or replace function public.corregir_hora(f date, t text, e time, s time, motivo text, uid uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare yo uuid := auth.uid(); quien uuid := coalesce(uid, auth.uid()); adm boolean := public.es_admin();
        m marcaciones; te timestamptz; tsal timestamptz; mot text := nullif(left(btrim(coalesce(motivo, '')), 300), '');
begin
  if yo is null then raise exception 'Iniciá sesión de nuevo'; end if;
  if quien <> yo and not adm then raise exception 'Solo la dirección corrige las horas de otra persona'; end if;
  if t not in ('Mañana', 'Tarde', 'Noche') then raise exception 'Turno no válido'; end if;
  if f > public.hoy_py() then raise exception 'No se pueden cargar horas de un día que todavía no llegó'; end if;
  if not adm and f < public.hoy_py() - 7 then raise exception 'Podés corregir tus horas de los últimos 7 días. Para algo más viejo, avisale a la dirección.'; end if;
  select * into m from marcaciones where user_id = quien and fecha = f and turno = t for update;
  if m.id is null and not public.debe_marcar(quien, f, t) then
    raise exception 'Ese día no hay % % en el horario', case when (select rol from perfiles where id = quien) = 'profe' then 'clase' else 'turno' end, public.turno_txt(t);
  end if;
  if e is null then raise exception 'Poné la hora de entrada'; end if;
  te := public.ts_py(f, e); tsal := case when s is not null then public.ts_py(f, s) end;
  -- lo que no cambió (al minuto) queda igual, con sus segundos
  if m.entrada is not null and date_trunc('minute', m.entrada) = te then te := m.entrada; end if;
  if m.salida is not null and tsal is not null and date_trunc('minute', m.salida) = tsal then tsal := m.salida; end if;
  if tsal is not null and tsal <= te then raise exception 'La salida tiene que ser después de la entrada'; end if;
  if te > now() + interval '2 minutes' or tsal > now() + interval '2 minutes' then raise exception 'No podés poner una hora que todavía no pasó'; end if;
  if m.id is not null and m.entrada is not distinct from te and m.salida is not distinct from tsal then
    if mot is not null and mot is distinct from m.motivo then update marcaciones set motivo = mot where id = m.id; end if;
    return;
  end if;
  insert into marcaciones (user_id, fecha, turno, entrada, salida, corregido_por, corregido_en, motivo)
  values (quien, f, t, te, tsal, yo, now(), mot)
  on conflict (user_id, fecha, turno) do update
    set entrada = excluded.entrada, salida = excluded.salida, corregido_por = excluded.corregido_por,
        corregido_en = excluded.corregido_en, motivo = coalesce(excluded.motivo, marcaciones.motivo);
  update oficina_turnos set marcado_en = coalesce(marcado_en, te)
   where user_id = quien and fecha = f and turno = t and estado <> 'rechazado' and marcado_en is null;
end $$;

-- La dirección borra una marcación (y el turno de oficina deja de contar como marcado)
create or replace function public.borrar_marcacion(mid uuid) returns void
language plpgsql security definer set search_path = public as $$
declare m marcaciones;
begin
  if not public.es_admin() then raise exception 'Solo la dirección borra horas'; end if;
  delete from marcaciones where id = mid returning * into m;
  if m.id is null then raise exception 'Esa marcación ya no existe'; end if;
  update oficina_turnos set marcado_en = null where user_id = m.user_id and fecha = m.fecha and turno = m.turno and marcado_en is not null;
end $$;

-- Compatibilidad: "Marcar turno" (versión anterior de la app) = marcar la entrada
create or replace function public.marcar_turno(tid uuid) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare tt text; r timestamptz;
begin
  if not public.es_staff() then raise exception 'Sin permiso'; end if;
  select turno into tt from oficina_turnos where id = tid and user_id = auth.uid() and fecha = public.hoy_py() and estado <> 'rechazado';
  if tt is null then raise exception 'Solo podés marcar tus turnos y el mismo día'; end if;
  select entrada into r from marcaciones where user_id = auth.uid() and fecha = public.hoy_py() and turno = tt;
  if r is not null then return r; end if;
  return public.marcar_hora(tt, 'entrada');
end $$;

alter table public.marcaciones enable row level security;
drop policy if exists marc_ver on public.marcaciones;
create policy marc_ver on public.marcaciones for select to authenticated using (user_id = auth.uid() or public.es_admin());
drop policy if exists marc_borrar on public.marcaciones;
create policy marc_borrar on public.marcaciones for delete to authenticated using (public.es_admin());
revoke all on public.marcaciones from anon, authenticated;
grant select, delete on public.marcaciones to authenticated;

-- ---------- caja chica -------------------------------------------------
-- La plata que la oficina aparta de las cuotas para los gastos de todos los días (hojas, impresiones, marcadores…).
-- ingreso: lo que se aparta de las cuotas (o algún aporte) · gasto: lo que se paga con esa plata
-- arqueo: alguien cuenta la plata de la caja; la diferencia con la app queda anotada y el saldo pasa a ser lo contado.
-- La oficina y la dirección anotan; cada una corrige lo suyo el mismo día; solo la dirección borra.
create table if not exists public.caja_movs (
  id          uuid primary key default gen_random_uuid(),
  tipo        text not null check (tipo in ('ingreso','gasto','arqueo')),
  fecha       date not null default public.hoy_py(),
  monto       bigint not null default 0,      -- ingreso y gasto: > 0 · arqueo: contado − saldo de la app
  categoria   text check (categoria is null or categoria in ('cuotas','aporte','impresion','pizarra','libreria','limpieza','retiro','otros')),
  concepto    text not null check (length(btrim(concepto)) between 1 and 200),
  detalle     text check (detalle is null or length(detalle) <= 1000),
  alumnos     int check (alumnos is null or alumnos between 1 and 5000),
  por_alumno  int check (por_alumno is null or por_alumno between 1 and 10000000),
  contado     bigint check (contado is null or contado >= 0),
  saldo_antes bigint,
  creado_por  uuid references auth.users(id) on delete set null,
  creado      timestamptz not null default now(),
  editado_por uuid references auth.users(id) on delete set null,
  editado     timestamptz,
  constraint caja_monto_chk check ((tipo = 'arqueo' and contado is not null) or (tipo <> 'arqueo' and monto > 0 and monto <= 100000000))
);
create index if not exists caja_movs_fecha_idx on public.caja_movs(fecha, creado);

create or replace function public.caja_sellar() returns trigger
language plpgsql security definer set search_path = public as $$
declare s bigint;
begin
  if auth.uid() is null then return new; end if;   -- cambios del sistema (p. ej. borrar una cuenta)
  new.concepto := btrim(coalesce(new.concepto, '')); new.detalle := nullif(btrim(coalesce(new.detalle, '')), '');
  if tg_op = 'INSERT' then
    perform pg_advisory_xact_lock(hashtext('caja_movs'));
    new.creado_por := auth.uid(); new.creado := now(); new.editado_por := null; new.editado := null;
  else
    if old.tipo = 'arqueo' then raise exception 'Un arqueo no se edita. Si hubo un error, contá la caja de nuevo.'; end if;
    if new.tipo is distinct from old.tipo then raise exception 'No se puede cambiar el tipo de movimiento'; end if;
    new.creado_por := old.creado_por; new.creado := old.creado;
    if (new.fecha, new.monto, new.categoria, new.concepto, new.detalle, new.alumnos, new.por_alumno)
       is distinct from (old.fecha, old.monto, old.categoria, old.concepto, old.detalle, old.alumnos, old.por_alumno) then
      new.editado_por := auth.uid(); new.editado := now();
    else new.editado_por := old.editado_por; new.editado := old.editado; end if;
  end if;
  if new.fecha > public.hoy_py() then raise exception 'La fecha no puede ser de un día que todavía no llegó'; end if;
  if new.tipo = 'ingreso' then
    new.categoria := coalesce(new.categoria, 'cuotas');
    if new.categoria not in ('cuotas', 'aporte') then raise exception 'Tipo de ingreso no válido'; end if;
    if new.categoria <> 'cuotas' then new.alumnos := null; new.por_alumno := null; end if;
    new.contado := null; new.saldo_antes := null;
  elsif new.tipo = 'gasto' then
    new.categoria := coalesce(new.categoria, 'otros');
    if new.categoria not in ('impresion', 'pizarra', 'libreria', 'limpieza', 'retiro', 'otros') then raise exception 'Tipo de gasto no válido'; end if;
    new.alumnos := null; new.por_alumno := null; new.contado := null; new.saldo_antes := null;
  else
    if new.contado is null or new.contado < 0 then raise exception 'Poné cuánta plata hay en la caja'; end if;
    select coalesce(sum(case tipo when 'gasto' then -monto else monto end), 0) into s from caja_movs;
    new.saldo_antes := s; new.monto := new.contado - s; new.categoria := null; new.alumnos := null; new.por_alumno := null;
  end if;
  return new;
end $$;
drop trigger if exists caja_sellar on public.caja_movs;
create trigger caja_sellar before insert or update on public.caja_movs for each row execute function public.caja_sellar();

alter table public.caja_movs enable row level security;
drop policy if exists caja_ver on public.caja_movs;
create policy caja_ver on public.caja_movs for select to authenticated using (public.es_staff());
drop policy if exists caja_crear on public.caja_movs;
create policy caja_crear on public.caja_movs for insert to authenticated with check (public.es_staff());
drop policy if exists caja_editar on public.caja_movs;
create policy caja_editar on public.caja_movs for update to authenticated
  using (public.es_admin() or (public.es_oficina() and creado_por = auth.uid() and (creado at time zone 'UTC' - interval '3 hours')::date = public.hoy_py()))
  with check (public.es_staff());
drop policy if exists caja_borrar on public.caja_movs;
create policy caja_borrar on public.caja_movs for delete to authenticated using (public.es_admin());
revoke all on public.caja_movs from anon;
grant select, insert, update, delete on public.caja_movs to authenticated;

grant execute on function public.marcar_hora(text, text), public.corregir_hora(date, text, time, time, text, uuid),
  public.borrar_marcacion(uuid), public.marcar_turno(uuid) to authenticated;
revoke execute on function public.marcar_hora(text, text), public.corregir_hora(date, text, time, time, text, uuid),
  public.borrar_marcacion(uuid), public.debe_marcar(uuid, date, text), public.caja_sellar() from public, anon;
revoke execute on function public.debe_marcar(uuid, date, text), public.caja_sellar() from authenticated;

-- ---------- registro de actividad: entrada/salida y caja chica ---------
-- "entrada 8:10 → 7:55" (null si no cambió)
create or replace function public.act_hora_cambio(o jsonb, n jsonb, k text) returns text
language sql stable as $$
  select case when (o ->> k) is not distinct from (n ->> k) then null
              else k || ' ' || case when o is not null then coalesce(public.hora_py((o ->> k)::timestamptz), '—') || ' → ' else '' end
                   || coalesce(public.hora_py((n ->> k)::timestamptz), '—') end
$$;

create or replace function public.actividad_anotar() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  t text := tg_table_name;
  o jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  n jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  r jsonb;
  acc text := case tg_op when 'INSERT' then 'crear' when 'UPDATE' then 'editar' else 'borrar' end;
  ign text[] := array['id', 'creado', 'act', 'por', 'registrado_por', 'nro', 'ficha_fecha', 'aviso_enviado', 'resuelto_por', 'resuelto_en',
                      'hecha_por', 'hecha_en', 'creado_por', 'editado_por', 'editado', 'enviado_en', 'actualizado', 'generado', 'clave',
                      'entrada_marcada', 'salida_marcada', 'corregido_por', 'corregido_en'];
  lbl jsonb := '{
    "nombre":"Nombre","apellido":"Apellido","ci":"Cédula","fecha_nac":"Fecha de nacimiento","tel":"Teléfono","ciudad":"Ciudad",
    "colegio":"Colegio","encargado":"Encargado","encargado_tel":"Tel. del encargado","programa":"Curso","ficha":"Ficha",
    "ficha_completa":"Ficha completa","grupo_id":"Grupo","estado":"Estado","descuento":"Descuento %","cuota_especial":"Cuota especial",
    "mat_exonerada":"Matrícula exonerada","obs":"Observaciones","email":"Correo","user_id":"Persona","link_id":"Link de inscripción",
    "alumno_id":"Alumno","item":"Ítem","concepto":"Concepto","monto":"Monto","fecha":"Fecha","metodo":"Forma de pago",
    "horario":"Horario","inicio":"Inicio","fin":"Fin","activo":"Activo","plan":"Plan de pagos","dias":"Días","prioridad":"Prioridad",
    "orden":"Orden","descripcion":"Descripción","materia":"Materia","maximo":"Puntaje máximo","codigo":"Código","titulo":"Título",
    "turno":"Turno","motivo":"Motivo","marcado_en":"Marcado","detalle":"Detalle","categoria":"Categoría","urgente":"Urgente",
    "vence":"Fecha límite","para":"Para","hecha":"Hecha","nota_cierre":"Nota","rol":"Rol","profesor_id":"Profe","profe_antes":"Profe antes",
    "monto_turno":"Pago por turno","valor":"Ajustes","enviado":"Enviada","semana_id":"Semana","tema":"Tema","nota":"Nota","marca":"Marca",
    "entrada":"Entrada","salida":"Salida","tipo":"Movimiento","alumnos":"Alumnos","por_alumno":"Por alumno","contado":"Contado","saldo_antes":"Saldo según la app"}';
  k text; k2 text; vo jsonb; vn jsonb; ch jsonb := '{}'::jsonb; campos text;
  quien text; mirol text; nom text; res text; al uuid; cl text; prev bigint; nomal text; g text; f text;
begin
  if uid is null then return null; end if;   -- cambios de la base o del sistema: no se anotan
  select coalesce(nullif(p.nombre, ''), p.email), p.rol into quien, mirol from perfiles p where p.id = uid;
  r := coalesce(n, o);

  -- listas y notas: una fila por lista / examen y persona, se van sumando las marcas de ese rato
  if t in ('asistencia', 'notas') then
    k := case t when 'asistencia' then 'marca' else 'nota' end;
    vo := case when o is not null then o -> k end; vn := case when n is not null then n -> k end;
    if tg_op = 'UPDATE' and vo is not distinct from vn then return null; end if;
    al := (r ->> 'alumno_id')::uuid;
    nomal := coalesce((select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = al), al::text);
    cl := case t when 'asistencia' then (r ->> 'grupo_id') || '|' || (r ->> 'fecha') || '|' || coalesce(r ->> 'turno', 'Mañana') else r ->> 'examen_id' end;
    select a.id into prev from actividad a
      where a.tabla = t and a.clave = cl and a.user_id = uid and (a.accion = 'borrar') = (tg_op = 'DELETE')
        and coalesce(a.hasta, a.cuando) > now() - interval '20 minutes'
      order by a.id desc limit 1;
    if prev is null then
      insert into actividad (user_id, quien, rol, tabla, accion, clave, resumen, cambios, hasta)
      values (uid, quien, mirol, t, acc, cl, '…', jsonb_build_object(nomal, jsonb_build_array(vo, vn)), now()) returning id into prev;
    else
      update actividad a set hasta = now(),
        cambios = case when a.cambios ? nomal then jsonb_set(a.cambios, array[nomal], jsonb_build_array(a.cambios -> nomal -> 0, vn))
                       else a.cambios || jsonb_build_object(nomal, jsonb_build_array(vo, vn)) end
      where a.id = prev;
    end if;
    if t = 'asistencia' then
      g := (select nombre from grupos where id = (r ->> 'grupo_id')::uuid);
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Llamó lista de ' when 'editar' then 'Corrigió la lista de ' else 'Borró la lista de ' end)
        || coalesce(g, 'un grupo') || ' · ' || to_char((r ->> 'fecha')::date, 'DD/MM') || ' ' || lower(coalesce(r ->> 'turno', 'Mañana')) || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
        || coalesce(' (' || (select string_agg(c || ' ' || m, ' · ' order by array_position(array['P','T','A','J'], m))
                             from (select v -> 1 ->> 0 as m, count(*) as c from jsonb_each(a.cambios) e(kk, v) where v -> 1 ->> 0 is not null group by 1) s) || ')', '')
      where a.id = prev;
    else
      select e.nombre, gg.nombre into nom, g from examenes e left join grupos gg on gg.id = e.grupo_id where e.id = (r ->> 'examen_id')::uuid;
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Cargó notas de ' when 'editar' then 'Corrigió notas de ' else 'Borró notas de ' end)
        || coalesce(nom, 'un examen') || coalesce(' (' || g || ')', '') || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
      where a.id = prev;
    end if;
    return null;
  end if;

  -- la marca del turno de oficina sale de la entrada/salida, que ya queda anotada en "marcaciones": no se repite
  if t = 'oficina_turnos' and tg_op = 'UPDATE' and (o - 'marcado_en') = (n - 'marcado_en') then return null; end if;

  -- qué cambió
  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(n) loop
      continue when k = any(ign);
      vo := o -> k; vn := n -> k;
      continue when vo is not distinct from vn;
      if jsonb_typeof(vo) = 'object' and jsonb_typeof(vn) = 'object' then
        for k2 in select x from (select jsonb_object_keys(vo) x union select jsonb_object_keys(vn)) s loop
          if (vo -> k2) is distinct from (vn -> k2) then ch := ch || jsonb_build_object(k || '.' || k2, jsonb_build_array(vo -> k2, vn -> k2)); end if;
        end loop;
      else
        ch := ch || jsonb_build_object(k, jsonb_build_array(public.act_valor(k, vo), public.act_valor(k, vn)));
      end if;
    end loop;
    if ch = '{}'::jsonb then return null; end if;
  else
    for k in select jsonb_object_keys(r) loop
      continue when k = any(ign) or jsonb_typeof(r -> k) in ('null', 'object', 'array') or r ->> k = '';
      continue when jsonb_typeof(r -> k) = 'boolean' and r ->> k = 'false';
      continue when t = 'alumnos' and k = 'descuento' and r ->> k = '0';
      ch := ch || jsonb_build_object(k, case when tg_op = 'INSERT' then jsonb_build_array(null, public.act_valor(k, r -> k))
                                             else jsonb_build_array(public.act_valor(k, r -> k), null) end);
    end loop;
  end if;
  select string_agg(coalesce(lbl ->> split_part(x, '.', 1), split_part(x, '.', 1))
                    || case when position('.' in x) > 0 and split_part(x, '.', 1) <> 'valor' then ' ' || split_part(x, '.', 2)
                            when split_part(x, '.', 1) = 'valor' then '' else '' end, ', ')
    into campos from (select distinct case when split_part(x0, '.', 1) = 'valor' then split_part(x0, '.', 2) else x0 end as x
                      from jsonb_object_keys(ch) x0) s;

  -- de quién / de qué se trata
  nom := case t
    when 'alumnos' then coalesce(nullif(btrim(coalesce(r ->> 'nombre', '') || ' ' || coalesce(r ->> 'apellido', '')), ''), r ->> 'email')
    when 'pagos' then (select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = (r ->> 'alumno_id')::uuid)
    when 'grupos' then r ->> 'nombre'
    when 'examenes' then r ->> 'nombre'
    when 'links_inscripcion' then r ->> 'titulo'
    when 'tareas' then r ->> 'titulo'
    when 'caja_movs' then r ->> 'concepto'
    when 'perfiles' then coalesce(nullif(r ->> 'nombre', ''), r ->> 'email')
    when 'profesores' then r ->> 'nombre'
    when 'disponibilidad' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    when 'cambios' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    else (select coalesce(nullif(nombre, ''), email) from perfiles where id = nullif(r ->> 'user_id', '')::uuid) end;
  nom := coalesce(nom, '—');
  al := case t when 'alumnos' then (r ->> 'id')::uuid when 'pagos' then (r ->> 'alumno_id')::uuid end;
  f := case when r ? 'fecha' then to_char((r ->> 'fecha')::date, 'DD/MM') end;
  g := case when r ? 'grupo_id' then (select nombre from grupos where id = nullif(r ->> 'grupo_id', '')::uuid) end;

  res := case t
    when 'alumnos' then case
      when acc = 'crear' then 'Alumno nuevo: ' || nom
      when acc = 'borrar' then 'Borró al alumno ' || nom
      when ch ? 'estado' and n ->> 'estado' = 'baja' then 'Dio de baja a ' || nom
      when ch ? 'estado' and o ->> 'estado' = 'baja' then 'Volvió a activar a ' || nom
      when ch ? 'grupo_id' and o ->> 'grupo_id' is null then 'Asignó a ' || nom || ' al grupo ' || coalesce(g, '—')
      when ch ? 'grupo_id' then 'Cambió de grupo a ' || nom || ': ' || coalesce(ch -> 'grupo_id' ->> 0, '—') || ' → ' || coalesce(g, '—')
      else 'Editó a ' || nom || ' (' || campos || ')' end
    when 'pagos' then case acc
      when 'crear' then 'Cobró ' || act_gs((r ->> 'monto')::numeric) || ' a ' || nom || ' · ' || coalesce(r ->> 'concepto', '') || ' · ' || coalesce(r ->> 'metodo', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
      when 'borrar' then 'Anuló el pago de ' || nom || ': ' || act_gs((r ->> 'monto')::numeric) || ' · ' || coalesce(r ->> 'concepto', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
      else 'Editó el pago de ' || nom || ' (recibo N° ' || coalesce(r ->> 'nro', '') || '): ' || campos end
    when 'examenes' then case acc when 'crear' then 'Creó el examen ' || nom || coalesce(' (' || g || ')', '')
      when 'borrar' then 'Borró el examen ' || nom || coalesce(' (' || g || ')', '') else 'Editó el examen ' || nom || ': ' || campos end
    when 'grupos' then case acc when 'crear' then 'Creó el grupo ' || nom when 'borrar' then 'Borró el grupo ' || nom else 'Editó el grupo ' || nom || ': ' || campos end
    when 'links_inscripcion' then case acc when 'crear' then 'Creó el link de inscripción ' || nom when 'borrar' then 'Borró el link de inscripción ' || nom
      else 'Editó el link de inscripción ' || nom || ': ' || campos end
    when 'oficina_turnos' then case
      when acc = 'crear' and r ->> 'estado' = 'pendiente' and (r ->> 'user_id')::uuid = uid then 'Pidió el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'crear' then 'Asignó a ' || nom || ' el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'borrar' then 'Quitó a ' || nom || ' del turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null and (r ->> 'user_id')::uuid = uid then 'Marcó su turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null then 'Marcó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'asignado' then 'Aprobó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      else 'Editó el turno de ' || nom || ' (' || f || '): ' || campos end
    when 'tareas' then case
      when acc = 'crear' then 'Anotó la tarea: ' || nom
      when acc = 'borrar' then 'Borró la tarea: ' || nom
      when ch ? 'hecha' and (n ->> 'hecha')::boolean then 'Hizo la tarea: ' || nom
      when ch ? 'hecha' then 'Volvió a abrir la tarea: ' || nom
      else 'Editó la tarea ' || nom || ' (' || campos || ')' end
    when 'cambios' then case
      when acc = 'crear' then 'Pidió cambio de clase: ' || coalesce(g, '') || ' · ' || coalesce(f, '') || ' ' || lower(coalesce(r ->> 'turno', ''))
      when acc = 'borrar' then 'Borró el pedido de cambio de ' || nom
      when ch ? 'estado' and n ->> 'estado' = 'aprobado' then 'Aprobó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      else 'Editó el pedido de cambio de ' || nom || ': ' || campos end
    when 'perfiles' then case
      when acc = 'crear' then 'Creó la cuenta de ' || nom
      when acc = 'borrar' then 'Borró la cuenta de ' || nom
      when ch ? 'rol' then 'Cambió el rol de ' || nom || ': ' || coalesce(o ->> 'rol', '') || ' → ' || coalesce(n ->> 'rol', '')
      when ch ? 'activo' and not (n ->> 'activo')::boolean then 'Quitó el acceso a ' || nom
      when ch ? 'activo' then 'Devolvió el acceso a ' || nom
      else 'Editó la cuenta de ' || nom || ': ' || campos end
    when 'profesores' then case acc when 'crear' then 'Sumó al profe ' || nom || ' al plantel' when 'borrar' then 'Borró al profe ' || nom || ' del plantel'
      else 'Editó al profe ' || nom || ': ' || campos end
    when 'disponibilidad' then case
      when (select user_id from profesores where id = (r ->> 'profesor_id')::uuid) = uid then 'Cargó su disponibilidad (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'oficina_disp' then case
      when (r ->> 'user_id')::uuid = uid then 'Cargó su disponibilidad de oficina (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de oficina de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'marcaciones' then case
      when acc = 'borrar' then 'Borró las horas de ' || nom || ' del ' || f || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'corregido_en') is not null and (n ->> 'corregido_en') is distinct from (o ->> 'corregido_en') then
        (case when acc = 'crear' then 'Cargó ' else 'Corrigió ' end)
        || case when (r ->> 'user_id')::uuid = uid then 'sus horas' else 'las horas de ' || nom end
        || ' del ' || f || ' (' || lower(r ->> 'turno') || '): '
        || coalesce(nullif(concat_ws(', ', public.act_hora_cambio(o, n, 'entrada'), public.act_hora_cambio(o, n, 'salida')), ''), 'sin cambios de hora')
        || coalesce(' · “' || nullif(n ->> 'motivo', '') || '”', '')
      when (n ->> 'salida_marcada') is not null and (o ->> 'salida_marcada') is null then
        'Marcó su salida: ' || public.hora_py((n ->> 'salida')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'entrada_marcada') is not null and (o ->> 'entrada_marcada') is null then
        'Marcó su entrada: ' || public.hora_py((n ->> 'entrada')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      else 'Editó las horas de ' || nom || ' (' || f || '): ' || coalesce(campos, '') end
    when 'caja_movs' then case
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' and r ->> 'categoria' = 'cuotas' then
        'Apartó ' || act_gs((r ->> 'monto')::numeric) || ' de las cuotas para la caja chica'
        || coalesce(' (' || (r ->> 'alumnos') || ' alumno' || case when r ->> 'alumnos' = '1' then '' else 's' end || ' × ' || act_gs((r ->> 'por_alumno')::numeric) || ')', '')
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' then 'Entró a la caja chica ' || act_gs((r ->> 'monto')::numeric) || ': ' || nom
      when acc = 'crear' and r ->> 'tipo' = 'gasto' then 'Pagó ' || act_gs((r ->> 'monto')::numeric) || ' de la caja chica: ' || nom
      when acc = 'crear' then 'Contó la caja chica: había ' || act_gs((r ->> 'contado')::numeric)
        || case when (r ->> 'monto')::bigint = 0 then ' (coincide con la app)' when (r ->> 'monto')::bigint < 0 then ' (faltaban ' || act_gs(-(r ->> 'monto')::numeric) || ')'
                else ' (sobraban ' || act_gs((r ->> 'monto')::numeric) || ')' end
      when acc = 'borrar' and r ->> 'tipo' = 'arqueo' then 'Borró de la caja chica el arqueo del ' || f
      when acc = 'borrar' then 'Borró de la caja chica: ' || act_gs((r ->> 'monto')::numeric) || ' · ' || nom || ' (' || f || ')'
      else 'Editó un movimiento de la caja chica (' || nom || '): ' || coalesce(campos, '') end
    when 'oficina_montos' then 'Cambió el pago por turno de ' || nom
    when 'config' then 'Cambió los ajustes: ' || coalesce(campos, '')
    else initcap(acc) || ' en ' || t end;

  insert into actividad (user_id, quien, rol, tabla, accion, clave, alumno_id, resumen, cambios)
  values (uid, quien, mirol, t, acc, coalesce(r ->> 'id', r ->> 'clave', r ->> 'user_id'), al, coalesce(res, initcap(acc) || ' en ' || t), ch);
  return null;
exception when others then
  -- el registro nunca debe trabar el trabajo de nadie
  raise warning 'actividad_anotar(%): %', t, sqlerrm;
  return null;
end $$;

do $$
declare t text;
begin
  foreach t in array array['alumnos', 'pagos', 'asistencia', 'notas', 'examenes', 'grupos', 'links_inscripcion', 'oficina_turnos',
                           'tareas', 'cambios', 'perfiles', 'profesores', 'disponibilidad', 'oficina_disp', 'oficina_montos', 'config',
                           'marcaciones', 'caja_movs'] loop
    execute format('drop trigger if exists zz_actividad on public.%I', t);
    execute format('create trigger zz_actividad after insert or update or delete on public.%I for each row execute function public.actividad_anotar()', t);
  end loop;
end $$;

revoke execute on function public.actividad_anotar(), public.tareas_sellar(), public.act_valor(text, jsonb),
  public.act_hora_cambio(jsonb, jsonb, text) from public, anon, authenticated;

-- en vivo: tareas y caja chica (oficina), actividad y horas (dirección)
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['tareas', 'actividad', 'marcaciones', 'caja_movs'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;

-- =====================================================================
--  Caja chica desde el cobro (16/11/2026)
--  Al registrar un pago se puede poner cuánto se aparta para la caja de la oficina:
--  queda en el pago (para_caja) y la base anota la entrada en la caja chica en el mismo momento.
--  Si se anula el pago, esa entrada se borra sola. Se puede volver a correr. También está al final de schema.sql.
-- =====================================================================

alter table public.pagos add column if not exists para_caja bigint;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'pagos_para_caja_chk') then
    alter table public.pagos add constraint pagos_para_caja_chk check (para_caja is null or (para_caja > 0 and para_caja <= monto));
  end if;
end $$;
alter table public.caja_movs add column if not exists pago_id uuid references public.pagos(id) on delete cascade;
create unique index if not exists caja_movs_pago_idx on public.caja_movs(pago_id) where pago_id is not null;

-- el pago anota (o actualiza / saca) su parte en la caja chica
create or replace function public.pago_a_caja() returns trigger
language plpgsql security definer set search_path = public as $$
declare nom text;
begin
  if coalesce(new.para_caja, 0) > 0 then
    select nullif(btrim(coalesce(nombre, '') || ' ' || coalesce(apellido, '')), '') into nom from alumnos where id = new.alumno_id;
    insert into caja_movs (tipo, categoria, concepto, monto, fecha, alumnos, por_alumno, pago_id)
    values ('ingreso', 'cuotas', left('Cobro a ' || coalesce(nom, 'un alumno') || ' · ' || new.concepto || ' (recibo N° ' || new.nro || ')', 200),
            new.para_caja, least(new.fecha, public.hoy_py()), 1, new.para_caja, new.id)
    on conflict (pago_id) where pago_id is not null
      do update set monto = excluded.monto, fecha = excluded.fecha, por_alumno = excluded.por_alumno;
  elsif tg_op = 'UPDATE' then
    delete from caja_movs where pago_id = new.id;
  end if;
  return null;
end $$;
drop trigger if exists pagos_a_caja on public.pagos;
create trigger pagos_a_caja after insert or update of para_caja, fecha on public.pagos for each row execute function public.pago_a_caja();

-- lo que viene de un cobro no se edita desde la caja (se cambia con el pago)
create or replace function public.caja_de_cobro() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and old.pago_id is not null and pg_trigger_depth() < 2 then
    raise exception 'Esto viene de un cobro (recibo): se corrige anulando el pago.';
  end if;
  return new;
end $$;
drop trigger if exists caja_de_cobro on public.caja_movs;
create trigger caja_de_cobro before update on public.caja_movs for each row execute function public.caja_de_cobro();
revoke execute on function public.pago_a_caja(), public.caja_de_cobro() from public, anon, authenticated;

-- registro de actividad: el cobro dice cuánto fue a la caja
create or replace function public.actividad_anotar() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  t text := tg_table_name;
  o jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  n jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  r jsonb;
  acc text := case tg_op when 'INSERT' then 'crear' when 'UPDATE' then 'editar' else 'borrar' end;
  ign text[] := array['id', 'creado', 'act', 'por', 'registrado_por', 'nro', 'ficha_fecha', 'aviso_enviado', 'resuelto_por', 'resuelto_en',
                      'hecha_por', 'hecha_en', 'creado_por', 'editado_por', 'editado', 'enviado_en', 'actualizado', 'generado', 'clave',
                      'entrada_marcada', 'salida_marcada', 'corregido_por', 'corregido_en', 'pago_id'];
  lbl jsonb := '{
    "nombre":"Nombre","apellido":"Apellido","ci":"Cédula","fecha_nac":"Fecha de nacimiento","tel":"Teléfono","ciudad":"Ciudad",
    "colegio":"Colegio","encargado":"Encargado","encargado_tel":"Tel. del encargado","programa":"Curso","ficha":"Ficha",
    "ficha_completa":"Ficha completa","grupo_id":"Grupo","estado":"Estado","descuento":"Descuento %","cuota_especial":"Cuota especial",
    "mat_exonerada":"Matrícula exonerada","obs":"Observaciones","email":"Correo","user_id":"Persona","link_id":"Link de inscripción",
    "alumno_id":"Alumno","item":"Ítem","concepto":"Concepto","monto":"Monto","fecha":"Fecha","metodo":"Forma de pago",
    "horario":"Horario","inicio":"Inicio","fin":"Fin","activo":"Activo","plan":"Plan de pagos","dias":"Días","prioridad":"Prioridad",
    "orden":"Orden","descripcion":"Descripción","materia":"Materia","maximo":"Puntaje máximo","codigo":"Código","titulo":"Título",
    "turno":"Turno","motivo":"Motivo","marcado_en":"Marcado","detalle":"Detalle","categoria":"Categoría","urgente":"Urgente",
    "vence":"Fecha límite","para":"Para","hecha":"Hecha","nota_cierre":"Nota","rol":"Rol","profesor_id":"Profe","profe_antes":"Profe antes",
    "monto_turno":"Pago por turno","valor":"Ajustes","enviado":"Enviada","semana_id":"Semana","tema":"Tema","nota":"Nota","marca":"Marca",
    "entrada":"Entrada","salida":"Salida","tipo":"Movimiento","alumnos":"Alumnos","por_alumno":"Por alumno","contado":"Contado","saldo_antes":"Saldo según la app","para_caja":"Para la caja chica"}';
  k text; k2 text; vo jsonb; vn jsonb; ch jsonb := '{}'::jsonb; campos text;
  quien text; mirol text; nom text; res text; al uuid; cl text; prev bigint; nomal text; g text; f text;
begin
  if uid is null then return null; end if;   -- cambios de la base o del sistema: no se anotan
  select coalesce(nullif(p.nombre, ''), p.email), p.rol into quien, mirol from perfiles p where p.id = uid;
  r := coalesce(n, o);

  -- listas y notas: una fila por lista / examen y persona, se van sumando las marcas de ese rato
  if t in ('asistencia', 'notas') then
    k := case t when 'asistencia' then 'marca' else 'nota' end;
    vo := case when o is not null then o -> k end; vn := case when n is not null then n -> k end;
    if tg_op = 'UPDATE' and vo is not distinct from vn then return null; end if;
    al := (r ->> 'alumno_id')::uuid;
    nomal := coalesce((select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = al), al::text);
    cl := case t when 'asistencia' then (r ->> 'grupo_id') || '|' || (r ->> 'fecha') || '|' || coalesce(r ->> 'turno', 'Mañana') else r ->> 'examen_id' end;
    select a.id into prev from actividad a
      where a.tabla = t and a.clave = cl and a.user_id = uid and (a.accion = 'borrar') = (tg_op = 'DELETE')
        and coalesce(a.hasta, a.cuando) > now() - interval '20 minutes'
      order by a.id desc limit 1;
    if prev is null then
      insert into actividad (user_id, quien, rol, tabla, accion, clave, resumen, cambios, hasta)
      values (uid, quien, mirol, t, acc, cl, '…', jsonb_build_object(nomal, jsonb_build_array(vo, vn)), now()) returning id into prev;
    else
      update actividad a set hasta = now(),
        cambios = case when a.cambios ? nomal then jsonb_set(a.cambios, array[nomal], jsonb_build_array(a.cambios -> nomal -> 0, vn))
                       else a.cambios || jsonb_build_object(nomal, jsonb_build_array(vo, vn)) end
      where a.id = prev;
    end if;
    if t = 'asistencia' then
      g := (select nombre from grupos where id = (r ->> 'grupo_id')::uuid);
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Llamó lista de ' when 'editar' then 'Corrigió la lista de ' else 'Borró la lista de ' end)
        || coalesce(g, 'un grupo') || ' · ' || to_char((r ->> 'fecha')::date, 'DD/MM') || ' ' || lower(coalesce(r ->> 'turno', 'Mañana')) || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
        || coalesce(' (' || (select string_agg(c || ' ' || m, ' · ' order by array_position(array['P','T','A','J'], m))
                             from (select v -> 1 ->> 0 as m, count(*) as c from jsonb_each(a.cambios) e(kk, v) where v -> 1 ->> 0 is not null group by 1) s) || ')', '')
      where a.id = prev;
    else
      select e.nombre, gg.nombre into nom, g from examenes e left join grupos gg on gg.id = e.grupo_id where e.id = (r ->> 'examen_id')::uuid;
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Cargó notas de ' when 'editar' then 'Corrigió notas de ' else 'Borró notas de ' end)
        || coalesce(nom, 'un examen') || coalesce(' (' || g || ')', '') || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
      where a.id = prev;
    end if;
    return null;
  end if;

  -- la marca del turno de oficina sale de la entrada/salida, que ya queda anotada en "marcaciones": no se repite
  if t = 'oficina_turnos' and tg_op = 'UPDATE' and (o - 'marcado_en') = (n - 'marcado_en') then return null; end if;

  -- qué cambió
  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(n) loop
      continue when k = any(ign);
      vo := o -> k; vn := n -> k;
      continue when vo is not distinct from vn;
      if jsonb_typeof(vo) = 'object' and jsonb_typeof(vn) = 'object' then
        for k2 in select x from (select jsonb_object_keys(vo) x union select jsonb_object_keys(vn)) s loop
          if (vo -> k2) is distinct from (vn -> k2) then ch := ch || jsonb_build_object(k || '.' || k2, jsonb_build_array(vo -> k2, vn -> k2)); end if;
        end loop;
      else
        ch := ch || jsonb_build_object(k, jsonb_build_array(public.act_valor(k, vo), public.act_valor(k, vn)));
      end if;
    end loop;
    if ch = '{}'::jsonb then return null; end if;
  else
    for k in select jsonb_object_keys(r) loop
      continue when k = any(ign) or jsonb_typeof(r -> k) in ('null', 'object', 'array') or r ->> k = '';
      continue when jsonb_typeof(r -> k) = 'boolean' and r ->> k = 'false';
      continue when t = 'alumnos' and k = 'descuento' and r ->> k = '0';
      ch := ch || jsonb_build_object(k, case when tg_op = 'INSERT' then jsonb_build_array(null, public.act_valor(k, r -> k))
                                             else jsonb_build_array(public.act_valor(k, r -> k), null) end);
    end loop;
  end if;
  select string_agg(coalesce(lbl ->> split_part(x, '.', 1), split_part(x, '.', 1))
                    || case when position('.' in x) > 0 and split_part(x, '.', 1) <> 'valor' then ' ' || split_part(x, '.', 2)
                            when split_part(x, '.', 1) = 'valor' then '' else '' end, ', ')
    into campos from (select distinct case when split_part(x0, '.', 1) = 'valor' then split_part(x0, '.', 2) else x0 end as x
                      from jsonb_object_keys(ch) x0) s;

  -- de quién / de qué se trata
  nom := case t
    when 'alumnos' then coalesce(nullif(btrim(coalesce(r ->> 'nombre', '') || ' ' || coalesce(r ->> 'apellido', '')), ''), r ->> 'email')
    when 'pagos' then (select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = (r ->> 'alumno_id')::uuid)
    when 'grupos' then r ->> 'nombre'
    when 'examenes' then r ->> 'nombre'
    when 'links_inscripcion' then r ->> 'titulo'
    when 'tareas' then r ->> 'titulo'
    when 'caja_movs' then r ->> 'concepto'
    when 'perfiles' then coalesce(nullif(r ->> 'nombre', ''), r ->> 'email')
    when 'profesores' then r ->> 'nombre'
    when 'disponibilidad' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    when 'cambios' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    else (select coalesce(nullif(nombre, ''), email) from perfiles where id = nullif(r ->> 'user_id', '')::uuid) end;
  nom := coalesce(nom, '—');
  al := case t when 'alumnos' then (r ->> 'id')::uuid when 'pagos' then (r ->> 'alumno_id')::uuid end;
  f := case when r ? 'fecha' then to_char((r ->> 'fecha')::date, 'DD/MM') end;
  g := case when r ? 'grupo_id' then (select nombre from grupos where id = nullif(r ->> 'grupo_id', '')::uuid) end;

  res := case t
    when 'alumnos' then case
      when acc = 'crear' then 'Alumno nuevo: ' || nom
      when acc = 'borrar' then 'Borró al alumno ' || nom
      when ch ? 'estado' and n ->> 'estado' = 'baja' then 'Dio de baja a ' || nom
      when ch ? 'estado' and o ->> 'estado' = 'baja' then 'Volvió a activar a ' || nom
      when ch ? 'grupo_id' and o ->> 'grupo_id' is null then 'Asignó a ' || nom || ' al grupo ' || coalesce(g, '—')
      when ch ? 'grupo_id' then 'Cambió de grupo a ' || nom || ': ' || coalesce(ch -> 'grupo_id' ->> 0, '—') || ' → ' || coalesce(g, '—')
      else 'Editó a ' || nom || ' (' || campos || ')' end
    when 'pagos' then case acc
      when 'crear' then 'Cobró ' || act_gs((r ->> 'monto')::numeric) || ' a ' || nom || ' · ' || coalesce(r ->> 'concepto', '') || ' · ' || coalesce(r ->> 'metodo', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
        || case when coalesce((r ->> 'para_caja')::numeric, 0) > 0 then ' · ' || act_gs((r ->> 'para_caja')::numeric) || ' para la caja chica' else '' end
      when 'borrar' then 'Anuló el pago de ' || nom || ': ' || act_gs((r ->> 'monto')::numeric) || ' · ' || coalesce(r ->> 'concepto', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
      else 'Editó el pago de ' || nom || ' (recibo N° ' || coalesce(r ->> 'nro', '') || '): ' || campos end
    when 'examenes' then case acc when 'crear' then 'Creó el examen ' || nom || coalesce(' (' || g || ')', '')
      when 'borrar' then 'Borró el examen ' || nom || coalesce(' (' || g || ')', '') else 'Editó el examen ' || nom || ': ' || campos end
    when 'grupos' then case acc when 'crear' then 'Creó el grupo ' || nom when 'borrar' then 'Borró el grupo ' || nom else 'Editó el grupo ' || nom || ': ' || campos end
    when 'links_inscripcion' then case acc when 'crear' then 'Creó el link de inscripción ' || nom when 'borrar' then 'Borró el link de inscripción ' || nom
      else 'Editó el link de inscripción ' || nom || ': ' || campos end
    when 'oficina_turnos' then case
      when acc = 'crear' and r ->> 'estado' = 'pendiente' and (r ->> 'user_id')::uuid = uid then 'Pidió el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'crear' then 'Asignó a ' || nom || ' el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'borrar' then 'Quitó a ' || nom || ' del turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null and (r ->> 'user_id')::uuid = uid then 'Marcó su turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null then 'Marcó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'asignado' then 'Aprobó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      else 'Editó el turno de ' || nom || ' (' || f || '): ' || campos end
    when 'tareas' then case
      when acc = 'crear' then 'Anotó la tarea: ' || nom
      when acc = 'borrar' then 'Borró la tarea: ' || nom
      when ch ? 'hecha' and (n ->> 'hecha')::boolean then 'Hizo la tarea: ' || nom
      when ch ? 'hecha' then 'Volvió a abrir la tarea: ' || nom
      else 'Editó la tarea ' || nom || ' (' || campos || ')' end
    when 'cambios' then case
      when acc = 'crear' then 'Pidió cambio de clase: ' || coalesce(g, '') || ' · ' || coalesce(f, '') || ' ' || lower(coalesce(r ->> 'turno', ''))
      when acc = 'borrar' then 'Borró el pedido de cambio de ' || nom
      when ch ? 'estado' and n ->> 'estado' = 'aprobado' then 'Aprobó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      else 'Editó el pedido de cambio de ' || nom || ': ' || campos end
    when 'perfiles' then case
      when acc = 'crear' then 'Creó la cuenta de ' || nom
      when acc = 'borrar' then 'Borró la cuenta de ' || nom
      when ch ? 'rol' then 'Cambió el rol de ' || nom || ': ' || coalesce(o ->> 'rol', '') || ' → ' || coalesce(n ->> 'rol', '')
      when ch ? 'activo' and not (n ->> 'activo')::boolean then 'Quitó el acceso a ' || nom
      when ch ? 'activo' then 'Devolvió el acceso a ' || nom
      else 'Editó la cuenta de ' || nom || ': ' || campos end
    when 'profesores' then case acc when 'crear' then 'Sumó al profe ' || nom || ' al plantel' when 'borrar' then 'Borró al profe ' || nom || ' del plantel'
      else 'Editó al profe ' || nom || ': ' || campos end
    when 'disponibilidad' then case
      when (select user_id from profesores where id = (r ->> 'profesor_id')::uuid) = uid then 'Cargó su disponibilidad (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'oficina_disp' then case
      when (r ->> 'user_id')::uuid = uid then 'Cargó su disponibilidad de oficina (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de oficina de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'marcaciones' then case
      when acc = 'borrar' then 'Borró las horas de ' || nom || ' del ' || f || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'corregido_en') is not null and (n ->> 'corregido_en') is distinct from (o ->> 'corregido_en') then
        (case when acc = 'crear' then 'Cargó ' else 'Corrigió ' end)
        || case when (r ->> 'user_id')::uuid = uid then 'sus horas' else 'las horas de ' || nom end
        || ' del ' || f || ' (' || lower(r ->> 'turno') || '): '
        || coalesce(nullif(concat_ws(', ', public.act_hora_cambio(o, n, 'entrada'), public.act_hora_cambio(o, n, 'salida')), ''), 'sin cambios de hora')
        || coalesce(' · “' || nullif(n ->> 'motivo', '') || '”', '')
      when (n ->> 'salida_marcada') is not null and (o ->> 'salida_marcada') is null then
        'Marcó su salida: ' || public.hora_py((n ->> 'salida')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'entrada_marcada') is not null and (o ->> 'entrada_marcada') is null then
        'Marcó su entrada: ' || public.hora_py((n ->> 'entrada')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      else 'Editó las horas de ' || nom || ' (' || f || '): ' || coalesce(campos, '') end
    when 'caja_movs' then case
      when acc = 'crear' and r ->> 'pago_id' is not null then 'Apartó ' || act_gs((r ->> 'monto')::numeric) || ' para la caja chica: ' || nom
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' and r ->> 'categoria' = 'cuotas' then
        'Apartó ' || act_gs((r ->> 'monto')::numeric) || ' de las cuotas para la caja chica'
        || coalesce(' (' || (r ->> 'alumnos') || ' alumno' || case when r ->> 'alumnos' = '1' then '' else 's' end || ' × ' || act_gs((r ->> 'por_alumno')::numeric) || ')', '')
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' then 'Entró a la caja chica ' || act_gs((r ->> 'monto')::numeric) || ': ' || nom
      when acc = 'crear' and r ->> 'tipo' = 'gasto' then 'Pagó ' || act_gs((r ->> 'monto')::numeric) || ' de la caja chica: ' || nom
      when acc = 'crear' then 'Contó la caja chica: había ' || act_gs((r ->> 'contado')::numeric)
        || case when (r ->> 'monto')::bigint = 0 then ' (coincide con la app)' when (r ->> 'monto')::bigint < 0 then ' (faltaban ' || act_gs(-(r ->> 'monto')::numeric) || ')'
                else ' (sobraban ' || act_gs((r ->> 'monto')::numeric) || ')' end
      when acc = 'borrar' and r ->> 'tipo' = 'arqueo' then 'Borró de la caja chica el arqueo del ' || f
      when acc = 'borrar' then 'Borró de la caja chica: ' || act_gs((r ->> 'monto')::numeric) || ' · ' || nom || ' (' || f || ')'
      else 'Editó un movimiento de la caja chica (' || nom || '): ' || coalesce(campos, '') end
    when 'oficina_montos' then 'Cambió el pago por turno de ' || nom
    when 'config' then 'Cambió los ajustes: ' || coalesce(campos, '')
    else initcap(acc) || ' en ' || t end;

  insert into actividad (user_id, quien, rol, tabla, accion, clave, alumno_id, resumen, cambios)
  values (uid, quien, mirol, t, acc, coalesce(r ->> 'id', r ->> 'clave', r ->> 'user_id'), al, coalesce(res, initcap(acc) || ' en ' || t), ch);
  return null;
exception when others then
  -- el registro nunca debe trabar el trabajo de nadie
  raise warning 'actividad_anotar(%): %', t, sqlerrm;
  return null;
end $$;


-- =====================================================================
--  Pedir acceso sin invitación (18/11/2026)
--  Desde la pantalla de entrada, un alumno crea su cuenta solo (sin link ni invitación):
--  pone nombre, apellido, cédula, celular y el grupo en el que está o se quiere inscribir.
--  - Si ya estaba cargado por la oficina (misma cédula, sin cuenta), queda como "coincidencia"
--    y la oficina confirma que es él/ella: se une la cuenta a su ficha (con sus pagos, notas, asistencia).
--  - Si no, completa su ficha en la app y la oficina le asigna el grupo (el que pidió viene elegido).
--  Nunca entra solo a un grupo: el grupo pedido queda aparte (grupo_pedido) hasta que la oficina lo asigna.
--  Se puede volver a correr. También está al final de schema.sql.
-- =====================================================================

alter table public.alumnos add column if not exists grupo_pedido uuid references public.grupos(id) on delete set null;
alter table public.alumnos add column if not exists coincide_id uuid references public.alumnos(id) on delete set null;
alter table public.alumnos add column if not exists pidio_acceso timestamptz;

-- Grupos que se pueden elegir al pedir acceso (solo nombre y curso; se ve sin cuenta)
create or replace function public.grupos_para_inscribir()
returns table (id uuid, nombre text, programa text)
language sql stable security definer set search_path = public as $$
  select g.id, g.nombre, g.programa from grupos g where g.activo is not false order by g.orden nulls last, g.nombre
$$;
grant execute on function public.grupos_para_inscribir() to anon, authenticated;

-- Alta de usuarios: igual que antes + el pedido de acceso sin invitación
create or replace function public.nuevo_usuario() returns trigger
language plpgsql security definer set search_path = public as $$
declare r text := 'alumno'; l links_inscripcion%rowtype; m jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
        ci_n text; gid uuid; prog text; igual uuid;
begin
  if exists (select 1 from config_privada where clave = 'admins' and valor ? lower(new.email)) then
    r := 'admin';
  elsif exists (select 1 from profesores where lower(email) = lower(new.email) and activo) then
    r := 'profe';   -- está en el plantel: entra como profe
  end if;
  insert into perfiles (id, email, nombre, rol)
  values (new.id, lower(new.email), left(btrim(coalesce(m->>'nombre', '') || ' ' || coalesce(m->>'apellido', '')), 120), r)
  on conflict (id) do nothing;
  update alumnos set user_id = new.id where lower(email) = lower(new.email) and user_id is null;
  update profesores set user_id = new.id where lower(email) = lower(new.email) and user_id is null;
  -- se registró con un link de inscripción: se crea su ficha con el curso del link
  if r = 'alumno' and coalesce(m->>'codigo', '') <> '' then
    select * into l from links_inscripcion where codigo = lower(m->>'codigo') and activo;
    if found and not exists (select 1 from alumnos where user_id = new.id or lower(email) = lower(new.email)) then
      insert into alumnos (email, user_id, programa, grupo_id, link_id, estado)
      values (lower(new.email), new.id, l.programa, l.grupo_id, l.id, 'invitado');
    end if;
  -- pidió acceso sin invitación: ficha con sus datos básicos y el grupo que pidió (sin entrar al grupo)
  elsif r = 'alumno' and m->>'pedido' = '1' and not exists (select 1 from alumnos where user_id = new.id or lower(email) = lower(new.email)) then
    begin
      ci_n := nullif(left(regexp_replace(coalesce(m->>'ci', ''), '\D', '', 'g'), 15), '');
      if coalesce(m->>'grupo', '') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        select g.id, g.programa into gid, prog from grupos g where g.id = (m->>'grupo')::uuid and g.activo is not false;
      end if;
      if ci_n is not null then
        select a.id into igual from alumnos a
         where a.user_id is null and a.estado <> 'baja' and regexp_replace(coalesce(a.ci, ''), '\D', '', 'g') = ci_n
         order by (a.grupo_id is not null) desc, a.creado desc limit 1;
      end if;
      insert into alumnos (email, user_id, nombre, apellido, ci, tel, programa, grupo_pedido, coincide_id, pidio_acceso, estado)
      values (lower(new.email), new.id, left(btrim(coalesce(m->>'nombre', '')), 80), left(btrim(coalesce(m->>'apellido', '')), 80), ci_n,
              nullif(left(btrim(coalesce(m->>'tel', '')), 30), ''), prog, gid, igual, now(), 'invitado');
    exception when others then
      raise warning 'pedido de acceso: %', sqlerrm;   -- la cuenta se crea igual; la oficina lo ve sin ficha
    end;
  end if;
  return new;
end $$;

-- La oficina confirma que el pedido es de un alumno que ya estaba cargado: une la cuenta a su ficha
create or replace function public.unir_alumno(nuevo uuid, existente uuid) returns void
language plpgsql security definer set search_path = public as $$
declare n alumnos; e alumnos;
begin
  if not public.es_staff() then raise exception 'Solo la oficina o la dirección'; end if;
  perform set_config('vibe.unir', '1', true);
  select * into n from alumnos where id = nuevo for update;
  select * into e from alumnos where id = existente for update;
  if n.id is null or e.id is null then raise exception 'No encontré a uno de los dos alumnos'; end if;
  if n.id = e.id then raise exception 'Es el mismo alumno'; end if;
  if n.user_id is null then raise exception 'El pedido no tiene cuenta'; end if;
  if e.user_id is not null then raise exception 'Ese alumno ya tiene otra cuenta en la app'; end if;
  if exists (select 1 from pagos where alumno_id = n.id) or exists (select 1 from asistencia where alumno_id = n.id)
     or exists (select 1 from notas where alumno_id = n.id) then
    raise exception 'El pedido ya tiene pagos, asistencia o notas: no se puede unir solo';
  end if;
  delete from alumnos where id = n.id;   -- libera la cuenta y el correo
  update alumnos set
    user_id = n.user_id, email = coalesce(email, n.email),
    nombre = coalesce(nullif(nombre, ''), n.nombre), apellido = coalesce(nullif(apellido, ''), n.apellido),
    ci = coalesce(ci, n.ci), tel = coalesce(tel, n.tel), fecha_nac = coalesce(fecha_nac, n.fecha_nac),
    ciudad = coalesce(ciudad, n.ciudad), colegio = coalesce(colegio, n.colegio),
    encargado = coalesce(encargado, n.encargado), encargado_tel = coalesce(encargado_tel, n.encargado_tel),
    programa = coalesce(programa, n.programa), ficha = n.ficha || ficha,   -- lo que ya tenía la oficina manda
    ficha_completa = ficha_completa or n.ficha_completa, ficha_fecha = coalesce(ficha_fecha, n.ficha_fecha),
    pidio_acceso = n.pidio_acceso, coincide_id = null
  where id = e.id;
  update perfiles set nombre = (select btrim(x.nombre || ' ' || x.apellido) from alumnos x where x.id = e.id) where id = n.user_id;
  perform set_config('vibe.unir', '', true);
end $$;
grant execute on function public.unir_alumno(uuid, uuid) to authenticated;
revoke execute on function public.unir_alumno(uuid, uuid) from public, anon;

-- registro de actividad: unir un pedido queda como una sola línea
create or replace function public.actividad_anotar() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  t text := tg_table_name;
  o jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  n jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  r jsonb;
  acc text := case tg_op when 'INSERT' then 'crear' when 'UPDATE' then 'editar' else 'borrar' end;
  ign text[] := array['id', 'creado', 'act', 'por', 'registrado_por', 'nro', 'ficha_fecha', 'aviso_enviado', 'resuelto_por', 'resuelto_en',
                      'hecha_por', 'hecha_en', 'creado_por', 'editado_por', 'editado', 'enviado_en', 'actualizado', 'generado', 'clave',
                      'entrada_marcada', 'salida_marcada', 'corregido_por', 'corregido_en', 'pago_id', 'coincide_id', 'pidio_acceso'];
  lbl jsonb := '{
    "nombre":"Nombre","apellido":"Apellido","ci":"Cédula","fecha_nac":"Fecha de nacimiento","tel":"Teléfono","ciudad":"Ciudad",
    "colegio":"Colegio","encargado":"Encargado","encargado_tel":"Tel. del encargado","programa":"Curso","ficha":"Ficha",
    "ficha_completa":"Ficha completa","grupo_id":"Grupo","estado":"Estado","descuento":"Descuento %","cuota_especial":"Cuota especial",
    "mat_exonerada":"Matrícula exonerada","obs":"Observaciones","email":"Correo","user_id":"Persona","link_id":"Link de inscripción",
    "alumno_id":"Alumno","item":"Ítem","concepto":"Concepto","monto":"Monto","fecha":"Fecha","metodo":"Forma de pago",
    "horario":"Horario","inicio":"Inicio","fin":"Fin","activo":"Activo","plan":"Plan de pagos","dias":"Días","prioridad":"Prioridad",
    "orden":"Orden","descripcion":"Descripción","materia":"Materia","maximo":"Puntaje máximo","codigo":"Código","titulo":"Título",
    "turno":"Turno","motivo":"Motivo","marcado_en":"Marcado","detalle":"Detalle","categoria":"Categoría","urgente":"Urgente",
    "vence":"Fecha límite","para":"Para","hecha":"Hecha","nota_cierre":"Nota","rol":"Rol","profesor_id":"Profe","profe_antes":"Profe antes",
    "monto_turno":"Pago por turno","valor":"Ajustes","enviado":"Enviada","semana_id":"Semana","tema":"Tema","nota":"Nota","marca":"Marca",
    "entrada":"Entrada","salida":"Salida","tipo":"Movimiento","alumnos":"Alumnos","por_alumno":"Por alumno","contado":"Contado","saldo_antes":"Saldo según la app","para_caja":"Para la caja chica","grupo_pedido":"Grupo pedido"}';
  k text; k2 text; vo jsonb; vn jsonb; ch jsonb := '{}'::jsonb; campos text;
  quien text; mirol text; nom text; res text; al uuid; cl text; prev bigint; nomal text; g text; f text;
begin
  if uid is null then return null; end if;   -- cambios de la base o del sistema: no se anotan
  -- al unir un pedido de acceso con el alumno que ya estaba cargado, el pedido se borra: no se anota como "borró al alumno"
  if tg_table_name = 'alumnos' and tg_op = 'DELETE' and current_setting('vibe.unir', true) = '1' then return null; end if;
  select coalesce(nullif(p.nombre, ''), p.email), p.rol into quien, mirol from perfiles p where p.id = uid;
  r := coalesce(n, o);

  -- listas y notas: una fila por lista / examen y persona, se van sumando las marcas de ese rato
  if t in ('asistencia', 'notas') then
    k := case t when 'asistencia' then 'marca' else 'nota' end;
    vo := case when o is not null then o -> k end; vn := case when n is not null then n -> k end;
    if tg_op = 'UPDATE' and vo is not distinct from vn then return null; end if;
    al := (r ->> 'alumno_id')::uuid;
    nomal := coalesce((select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = al), al::text);
    cl := case t when 'asistencia' then (r ->> 'grupo_id') || '|' || (r ->> 'fecha') || '|' || coalesce(r ->> 'turno', 'Mañana') else r ->> 'examen_id' end;
    select a.id into prev from actividad a
      where a.tabla = t and a.clave = cl and a.user_id = uid and (a.accion = 'borrar') = (tg_op = 'DELETE')
        and coalesce(a.hasta, a.cuando) > now() - interval '20 minutes'
      order by a.id desc limit 1;
    if prev is null then
      insert into actividad (user_id, quien, rol, tabla, accion, clave, resumen, cambios, hasta)
      values (uid, quien, mirol, t, acc, cl, '…', jsonb_build_object(nomal, jsonb_build_array(vo, vn)), now()) returning id into prev;
    else
      update actividad a set hasta = now(),
        cambios = case when a.cambios ? nomal then jsonb_set(a.cambios, array[nomal], jsonb_build_array(a.cambios -> nomal -> 0, vn))
                       else a.cambios || jsonb_build_object(nomal, jsonb_build_array(vo, vn)) end
      where a.id = prev;
    end if;
    if t = 'asistencia' then
      g := (select nombre from grupos where id = (r ->> 'grupo_id')::uuid);
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Llamó lista de ' when 'editar' then 'Corrigió la lista de ' else 'Borró la lista de ' end)
        || coalesce(g, 'un grupo') || ' · ' || to_char((r ->> 'fecha')::date, 'DD/MM') || ' ' || lower(coalesce(r ->> 'turno', 'Mañana')) || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
        || coalesce(' (' || (select string_agg(c || ' ' || m, ' · ' order by array_position(array['P','T','A','J'], m))
                             from (select v -> 1 ->> 0 as m, count(*) as c from jsonb_each(a.cambios) e(kk, v) where v -> 1 ->> 0 is not null group by 1) s) || ')', '')
      where a.id = prev;
    else
      select e.nombre, gg.nombre into nom, g from examenes e left join grupos gg on gg.id = e.grupo_id where e.id = (r ->> 'examen_id')::uuid;
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Cargó notas de ' when 'editar' then 'Corrigió notas de ' else 'Borró notas de ' end)
        || coalesce(nom, 'un examen') || coalesce(' (' || g || ')', '') || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
      where a.id = prev;
    end if;
    return null;
  end if;

  -- la marca del turno de oficina sale de la entrada/salida, que ya queda anotada en "marcaciones": no se repite
  if t = 'oficina_turnos' and tg_op = 'UPDATE' and (o - 'marcado_en') = (n - 'marcado_en') then return null; end if;

  -- qué cambió
  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(n) loop
      continue when k = any(ign);
      vo := o -> k; vn := n -> k;
      continue when vo is not distinct from vn;
      if jsonb_typeof(vo) = 'object' and jsonb_typeof(vn) = 'object' then
        for k2 in select x from (select jsonb_object_keys(vo) x union select jsonb_object_keys(vn)) s loop
          if (vo -> k2) is distinct from (vn -> k2) then ch := ch || jsonb_build_object(k || '.' || k2, jsonb_build_array(vo -> k2, vn -> k2)); end if;
        end loop;
      else
        ch := ch || jsonb_build_object(k, jsonb_build_array(public.act_valor(k, vo), public.act_valor(k, vn)));
      end if;
    end loop;
    if ch = '{}'::jsonb then return null; end if;
  else
    for k in select jsonb_object_keys(r) loop
      continue when k = any(ign) or jsonb_typeof(r -> k) in ('null', 'object', 'array') or r ->> k = '';
      continue when jsonb_typeof(r -> k) = 'boolean' and r ->> k = 'false';
      continue when t = 'alumnos' and k = 'descuento' and r ->> k = '0';
      ch := ch || jsonb_build_object(k, case when tg_op = 'INSERT' then jsonb_build_array(null, public.act_valor(k, r -> k))
                                             else jsonb_build_array(public.act_valor(k, r -> k), null) end);
    end loop;
  end if;
  select string_agg(coalesce(lbl ->> split_part(x, '.', 1), split_part(x, '.', 1))
                    || case when position('.' in x) > 0 and split_part(x, '.', 1) <> 'valor' then ' ' || split_part(x, '.', 2)
                            when split_part(x, '.', 1) = 'valor' then '' else '' end, ', ')
    into campos from (select distinct case when split_part(x0, '.', 1) = 'valor' then split_part(x0, '.', 2) else x0 end as x
                      from jsonb_object_keys(ch) x0) s;

  -- de quién / de qué se trata
  nom := case t
    when 'alumnos' then coalesce(nullif(btrim(coalesce(r ->> 'nombre', '') || ' ' || coalesce(r ->> 'apellido', '')), ''), r ->> 'email')
    when 'pagos' then (select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = (r ->> 'alumno_id')::uuid)
    when 'grupos' then r ->> 'nombre'
    when 'examenes' then r ->> 'nombre'
    when 'links_inscripcion' then r ->> 'titulo'
    when 'tareas' then r ->> 'titulo'
    when 'caja_movs' then r ->> 'concepto'
    when 'perfiles' then coalesce(nullif(r ->> 'nombre', ''), r ->> 'email')
    when 'profesores' then r ->> 'nombre'
    when 'disponibilidad' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    when 'cambios' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    else (select coalesce(nullif(nombre, ''), email) from perfiles where id = nullif(r ->> 'user_id', '')::uuid) end;
  nom := coalesce(nom, '—');
  al := case t when 'alumnos' then (r ->> 'id')::uuid when 'pagos' then (r ->> 'alumno_id')::uuid end;
  f := case when r ? 'fecha' then to_char((r ->> 'fecha')::date, 'DD/MM') end;
  g := case when r ? 'grupo_id' then (select nombre from grupos where id = nullif(r ->> 'grupo_id', '')::uuid) end;

  res := case t
    when 'alumnos' then case
      when acc = 'crear' then 'Alumno nuevo: ' || nom
      when acc = 'borrar' then 'Borró al alumno ' || nom
      when ch ? 'user_id' and o ->> 'user_id' is null and current_setting('vibe.unir', true) = '1' then
        'Unió la cuenta de ' || coalesce(n ->> 'email', 'la app') || ' a ' || nom || ' (ya estaba cargado)'
      when ch ? 'estado' and n ->> 'estado' = 'baja' then 'Dio de baja a ' || nom
      when ch ? 'estado' and o ->> 'estado' = 'baja' then 'Volvió a activar a ' || nom
      when ch ? 'grupo_id' and o ->> 'grupo_id' is null then 'Asignó a ' || nom || ' al grupo ' || coalesce(g, '—')
      when ch ? 'grupo_id' then 'Cambió de grupo a ' || nom || ': ' || coalesce(ch -> 'grupo_id' ->> 0, '—') || ' → ' || coalesce(g, '—')
      else 'Editó a ' || nom || ' (' || campos || ')' end
    when 'pagos' then case acc
      when 'crear' then 'Cobró ' || act_gs((r ->> 'monto')::numeric) || ' a ' || nom || ' · ' || coalesce(r ->> 'concepto', '') || ' · ' || coalesce(r ->> 'metodo', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
        || case when coalesce((r ->> 'para_caja')::numeric, 0) > 0 then ' · ' || act_gs((r ->> 'para_caja')::numeric) || ' para la caja chica' else '' end
      when 'borrar' then 'Anuló el pago de ' || nom || ': ' || act_gs((r ->> 'monto')::numeric) || ' · ' || coalesce(r ->> 'concepto', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
      else 'Editó el pago de ' || nom || ' (recibo N° ' || coalesce(r ->> 'nro', '') || '): ' || campos end
    when 'examenes' then case acc when 'crear' then 'Creó el examen ' || nom || coalesce(' (' || g || ')', '')
      when 'borrar' then 'Borró el examen ' || nom || coalesce(' (' || g || ')', '') else 'Editó el examen ' || nom || ': ' || campos end
    when 'grupos' then case acc when 'crear' then 'Creó el grupo ' || nom when 'borrar' then 'Borró el grupo ' || nom else 'Editó el grupo ' || nom || ': ' || campos end
    when 'links_inscripcion' then case acc when 'crear' then 'Creó el link de inscripción ' || nom when 'borrar' then 'Borró el link de inscripción ' || nom
      else 'Editó el link de inscripción ' || nom || ': ' || campos end
    when 'oficina_turnos' then case
      when acc = 'crear' and r ->> 'estado' = 'pendiente' and (r ->> 'user_id')::uuid = uid then 'Pidió el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'crear' then 'Asignó a ' || nom || ' el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'borrar' then 'Quitó a ' || nom || ' del turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null and (r ->> 'user_id')::uuid = uid then 'Marcó su turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null then 'Marcó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'asignado' then 'Aprobó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      else 'Editó el turno de ' || nom || ' (' || f || '): ' || campos end
    when 'tareas' then case
      when acc = 'crear' then 'Anotó la tarea: ' || nom
      when acc = 'borrar' then 'Borró la tarea: ' || nom
      when ch ? 'hecha' and (n ->> 'hecha')::boolean then 'Hizo la tarea: ' || nom
      when ch ? 'hecha' then 'Volvió a abrir la tarea: ' || nom
      else 'Editó la tarea ' || nom || ' (' || campos || ')' end
    when 'cambios' then case
      when acc = 'crear' then 'Pidió cambio de clase: ' || coalesce(g, '') || ' · ' || coalesce(f, '') || ' ' || lower(coalesce(r ->> 'turno', ''))
      when acc = 'borrar' then 'Borró el pedido de cambio de ' || nom
      when ch ? 'estado' and n ->> 'estado' = 'aprobado' then 'Aprobó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      else 'Editó el pedido de cambio de ' || nom || ': ' || campos end
    when 'perfiles' then case
      when acc = 'crear' then 'Creó la cuenta de ' || nom
      when acc = 'borrar' then 'Borró la cuenta de ' || nom
      when ch ? 'rol' then 'Cambió el rol de ' || nom || ': ' || coalesce(o ->> 'rol', '') || ' → ' || coalesce(n ->> 'rol', '')
      when ch ? 'activo' and not (n ->> 'activo')::boolean then 'Quitó el acceso a ' || nom
      when ch ? 'activo' then 'Devolvió el acceso a ' || nom
      else 'Editó la cuenta de ' || nom || ': ' || campos end
    when 'profesores' then case acc when 'crear' then 'Sumó al profe ' || nom || ' al plantel' when 'borrar' then 'Borró al profe ' || nom || ' del plantel'
      else 'Editó al profe ' || nom || ': ' || campos end
    when 'disponibilidad' then case
      when (select user_id from profesores where id = (r ->> 'profesor_id')::uuid) = uid then 'Cargó su disponibilidad (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'oficina_disp' then case
      when (r ->> 'user_id')::uuid = uid then 'Cargó su disponibilidad de oficina (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de oficina de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'marcaciones' then case
      when acc = 'borrar' then 'Borró las horas de ' || nom || ' del ' || f || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'corregido_en') is not null and (n ->> 'corregido_en') is distinct from (o ->> 'corregido_en') then
        (case when acc = 'crear' then 'Cargó ' else 'Corrigió ' end)
        || case when (r ->> 'user_id')::uuid = uid then 'sus horas' else 'las horas de ' || nom end
        || ' del ' || f || ' (' || lower(r ->> 'turno') || '): '
        || coalesce(nullif(concat_ws(', ', public.act_hora_cambio(o, n, 'entrada'), public.act_hora_cambio(o, n, 'salida')), ''), 'sin cambios de hora')
        || coalesce(' · “' || nullif(n ->> 'motivo', '') || '”', '')
      when (n ->> 'salida_marcada') is not null and (o ->> 'salida_marcada') is null then
        'Marcó su salida: ' || public.hora_py((n ->> 'salida')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'entrada_marcada') is not null and (o ->> 'entrada_marcada') is null then
        'Marcó su entrada: ' || public.hora_py((n ->> 'entrada')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      else 'Editó las horas de ' || nom || ' (' || f || '): ' || coalesce(campos, '') end
    when 'caja_movs' then case
      when acc = 'crear' and r ->> 'pago_id' is not null then 'Apartó ' || act_gs((r ->> 'monto')::numeric) || ' para la caja chica: ' || nom
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' and r ->> 'categoria' = 'cuotas' then
        'Apartó ' || act_gs((r ->> 'monto')::numeric) || ' de las cuotas para la caja chica'
        || coalesce(' (' || (r ->> 'alumnos') || ' alumno' || case when r ->> 'alumnos' = '1' then '' else 's' end || ' × ' || act_gs((r ->> 'por_alumno')::numeric) || ')', '')
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' then 'Entró a la caja chica ' || act_gs((r ->> 'monto')::numeric) || ': ' || nom
      when acc = 'crear' and r ->> 'tipo' = 'gasto' then 'Pagó ' || act_gs((r ->> 'monto')::numeric) || ' de la caja chica: ' || nom
      when acc = 'crear' then 'Contó la caja chica: había ' || act_gs((r ->> 'contado')::numeric)
        || case when (r ->> 'monto')::bigint = 0 then ' (coincide con la app)' when (r ->> 'monto')::bigint < 0 then ' (faltaban ' || act_gs(-(r ->> 'monto')::numeric) || ')'
                else ' (sobraban ' || act_gs((r ->> 'monto')::numeric) || ')' end
      when acc = 'borrar' and r ->> 'tipo' = 'arqueo' then 'Borró de la caja chica el arqueo del ' || f
      when acc = 'borrar' then 'Borró de la caja chica: ' || act_gs((r ->> 'monto')::numeric) || ' · ' || nom || ' (' || f || ')'
      else 'Editó un movimiento de la caja chica (' || nom || '): ' || coalesce(campos, '') end
    when 'oficina_montos' then 'Cambió el pago por turno de ' || nom
    when 'config' then 'Cambió los ajustes: ' || coalesce(campos, '')
    else initcap(acc) || ' en ' || t end;

  insert into actividad (user_id, quien, rol, tabla, accion, clave, alumno_id, resumen, cambios)
  values (uid, quien, mirol, t, acc, coalesce(r ->> 'id', r ->> 'clave', r ->> 'user_id'), al, coalesce(res, initcap(acc) || ' en ' || t), ch);
  return null;
exception when others then
  -- el registro nunca debe trabar el trabajo de nadie
  raise warning 'actividad_anotar(%): %', t, sqlerrm;
  return null;
end $$;


-- =====================================================================
--  Examen común a varios grupos (21/11/2026)
--  Cada grupo sigue teniendo su fila en "examenes" (con los mismos permisos de siempre: cada profe ve y carga
--  solo sus grupos). Las filas del mismo examen comparten "comun", y así la app carga las notas grupo por grupo
--  y muestra / exporta la lista completa de todos los que lo rindieron.
--  Se puede volver a correr. También está al final de schema.sql.
-- =====================================================================
alter table public.examenes add column if not exists comun uuid;
create index if not exists examenes_comun_idx on public.examenes(comun) where comun is not null;

-- ============ corrección con la cámara (supabase/correccion-omr.sql) ============
-- Corrección de exámenes con la cámara (hoja de respuestas VIBE).
-- La clave de cada examen queda en una tabla aparte que los alumnos NO pueden leer.
-- Cada nota guarda además lo que marcó el alumno (respuestas) y la fila (versión) del examen.

alter table public.notas add column if not exists respuestas text;     -- una letra por pregunta: a-e, '-' en blanco, '*' doble marca
alter table public.notas add column if not exists fila smallint;
do $$ begin
  alter table public.notas add constraint notas_fila_ck check (fila between 1 and 4);
exception when duplicate_object then null; end $$;

create table if not exists public.examen_claves (
  examen_id    uuid primary key references public.examenes(id) on delete cascade,
  formato      text not null check (formato in ('ing', 'becas', 'med')),
  preguntas    int  not null check (preguntas between 1 and 60),
  opciones     int  not null check (opciones between 2 and 5),
  claves       jsonb not null default '{}'::jsonb,                     -- {"1": "abcd…", "2": "…"}: una clave por fila
  editado_por  uuid default auth.uid() references auth.users(id) on delete set null,
  editado_en   timestamptz not null default now()
);
alter table public.examen_claves enable row level security;

-- la ven la dirección, la oficina y el profe que da clase en ese grupo; los alumnos no
drop policy if exists examen_claves_ver on public.examen_claves;
create policy examen_claves_ver on public.examen_claves for select to authenticated
  using (public.es_staff() or exists (select 1 from public.examenes e where e.id = examen_id and public.da_clase(e.grupo_id)));
-- no hay políticas de escritura: se guarda solo con guardar_clave(), que valida y la copia a todos los grupos del examen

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
    if v is null or length(v) <> n or v !~ ('^[a-' || substr('abcde', o, 1) || ']+$') then
      raise exception 'A la clave de la fila % le faltan respuestas: tienen que ser % (letras %)', k, n, upper(substr('abcde', 1, o));
    end if;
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

  -- si se corrigió la clave, se recalculan las notas de las hojas ya leídas
  for r in select nt.examen_id, nt.alumno_id, nt.respuestas, nt.fila, nt.nota from notas nt where nt.examen_id = any(ids) and nt.respuestas is not null loop
    kc := coalesce(unica, cl ->> r.fila::text);
    if kc is null then continue; end if;
    select count(*) into b from generate_series(1, n) i where substr(r.respuestas, i, 1) = substr(kc, i, 1);
    if b <> r.nota then
      update notas set nota = b where examen_id = r.examen_id and alumno_id = r.alumno_id;
      cambiadas := cambiadas + 1;
    end if;
  end loop;
  return cambiadas;
end $$;
revoke all on function public.guardar_clave(uuid, text, jsonb) from public, anon;
grant execute on function public.guardar_clave(uuid, text, jsonb) to authenticated;

-- ============ clases extra de una semana (supabase/horario-extra.sql) ============
-- Clases extra de una semana: días o turnos que el grupo no tiene normalmente (por ejemplo, sábado y domingo
-- solo esta semana), sin cambiar el grupo. Se guardan junto a las materias de esa semana.
alter table public.materias_semana add column if not exists extra jsonb not null default '{}'::jsonb;   -- {"Sáb":"M","Dom":"MT"}

-- Publicar: además de los días del grupo, valen los días extra de esa semana.
create or replace function public.publicar_horario(sem uuid) returns int
language plpgsql security definer set search_path = public as $$
declare w semanas; h jsonb; g record; s jsonb; f date; code text; ex text; n int := 0;
  dias text[] := array['Lun','Mar','Mié','Jue','Vie','Sáb','Dom'];
begin
  if not public.es_admin() then raise exception 'Solo la dirección publica el horario'; end if;
  select * into w from semanas where id = sem;
  if not found then raise exception 'No existe la semana'; end if;
  select data into h from horarios where semana_id = sem order by generado desc limit 1;
  if h is null then raise exception 'Todavía no se armó el horario de esta semana'; end if;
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
      ex := null;
      select m.extra->>(s->>'day') into ex from materias_semana m where m.semana_id = sem and m.grupo_id::text = g.key;
      ex := coalesce(ex, '-');
      continue when not ((s->>'turno' = 'Mañana' and (code in ('M','MT') or ex in ('M','MT')))
                      or (s->>'turno' = 'Tarde' and (code in ('T','MT') or ex in ('T','MT'))));
      f := w.lunes + array_position(dias, s->>'day') - 1;
      insert into clases (grupo_id, fecha, turno, materia, tema, profesor_id, semana_id)
      values (g.key::uuid, f, s->>'turno', s->>'materia', nullif(s->>'tema', ''),
              case when s->>'materia' = 'examen' then null
                   else (select pr.id from profesores pr where pr.id::text = nullif(s->>'profe', '')) end, sem)
      on conflict (grupo_id, fecha, turno) do update
        set materia = excluded.materia, tema = excluded.tema, profesor_id = excluded.profesor_id, semana_id = excluded.semana_id;
      n := n + 1;
    end loop;
  end loop;
  -- los cambios ya aprobados por la dirección se mantienen aunque se vuelva a publicar
  update clases c set profesor_id = x.profesor_id
    from cambios x
   where x.estado = 'aprobado' and x.grupo_id = c.grupo_id and x.fecha = c.fecha and x.turno = c.turno
     and c.fecha between w.lunes and w.lunes + 6;
  update semanas set publicada = now() where id = sem;
  return n;
end $$;

-- ============ ordenar grupos en el horario (supabase/orden-grupos.sql) ============
-- Ordenar los grupos en el horario con flechas (Armar y Semana). Solo la dirección.
-- El orden es solo cómo se ven los grupos (horario, imagen, listas): no se anota en la Actividad.
create or replace function public.ordenar_grupos(ids uuid[]) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.es_admin() then raise exception 'Solo la dirección ordena los grupos'; end if;
  if ids is null or cardinality(ids) = 0 then return 0; end if;
  perform set_config('vibe.orden', '1', true);
  update grupos g set orden = x.i::int
    from unnest(ids) with ordinality as x(id, i)
   where g.id = x.id and g.orden is distinct from x.i::int;
  get diagnostics n = row_count;
  perform set_config('vibe.orden', '', true);
  return n;
end $$;
revoke all on function public.ordenar_grupos(uuid[]) from public, anon;
grant execute on function public.ordenar_grupos(uuid[]) to authenticated;

-- registro de actividad: igual que antes, más la línea que saltea el reordenamiento de grupos
create or replace function public.actividad_anotar() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  t text := tg_table_name;
  o jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  n jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  r jsonb;
  acc text := case tg_op when 'INSERT' then 'crear' when 'UPDATE' then 'editar' else 'borrar' end;
  ign text[] := array['id', 'creado', 'act', 'por', 'registrado_por', 'nro', 'ficha_fecha', 'aviso_enviado', 'resuelto_por', 'resuelto_en',
                      'hecha_por', 'hecha_en', 'creado_por', 'editado_por', 'editado', 'enviado_en', 'actualizado', 'generado', 'clave',
                      'entrada_marcada', 'salida_marcada', 'corregido_por', 'corregido_en', 'pago_id', 'coincide_id', 'pidio_acceso'];
  lbl jsonb := '{
    "nombre":"Nombre","apellido":"Apellido","ci":"Cédula","fecha_nac":"Fecha de nacimiento","tel":"Teléfono","ciudad":"Ciudad",
    "colegio":"Colegio","encargado":"Encargado","encargado_tel":"Tel. del encargado","programa":"Curso","ficha":"Ficha",
    "ficha_completa":"Ficha completa","grupo_id":"Grupo","estado":"Estado","descuento":"Descuento %","cuota_especial":"Cuota especial",
    "mat_exonerada":"Matrícula exonerada","obs":"Observaciones","email":"Correo","user_id":"Persona","link_id":"Link de inscripción",
    "alumno_id":"Alumno","item":"Ítem","concepto":"Concepto","monto":"Monto","fecha":"Fecha","metodo":"Forma de pago",
    "horario":"Horario","inicio":"Inicio","fin":"Fin","activo":"Activo","plan":"Plan de pagos","dias":"Días","prioridad":"Prioridad",
    "orden":"Orden","descripcion":"Descripción","materia":"Materia","maximo":"Puntaje máximo","codigo":"Código","titulo":"Título",
    "turno":"Turno","motivo":"Motivo","marcado_en":"Marcado","detalle":"Detalle","categoria":"Categoría","urgente":"Urgente",
    "vence":"Fecha límite","para":"Para","hecha":"Hecha","nota_cierre":"Nota","rol":"Rol","profesor_id":"Profe","profe_antes":"Profe antes",
    "monto_turno":"Pago por turno","valor":"Ajustes","enviado":"Enviada","semana_id":"Semana","tema":"Tema","nota":"Nota","marca":"Marca",
    "entrada":"Entrada","salida":"Salida","tipo":"Movimiento","alumnos":"Alumnos","por_alumno":"Por alumno","contado":"Contado","saldo_antes":"Saldo según la app","para_caja":"Para la caja chica","grupo_pedido":"Grupo pedido"}';
  k text; k2 text; vo jsonb; vn jsonb; ch jsonb := '{}'::jsonb; campos text;
  quien text; mirol text; nom text; res text; al uuid; cl text; prev bigint; nomal text; g text; f text;
begin
  if uid is null then return null; end if;   -- cambios de la base o del sistema: no se anotan
  -- al unir un pedido de acceso con el alumno que ya estaba cargado, el pedido se borra: no se anota como "borró al alumno"
  if tg_table_name = 'alumnos' and tg_op = 'DELETE' and current_setting('vibe.unir', true) = '1' then return null; end if;
  -- reordenar los grupos en el horario (ordenar_grupos) es solo cómo se ven: no se anota
  if tg_table_name = 'grupos' and current_setting('vibe.orden', true) = '1' then return null; end if;
  select coalesce(nullif(p.nombre, ''), p.email), p.rol into quien, mirol from perfiles p where p.id = uid;
  r := coalesce(n, o);

  -- listas y notas: una fila por lista / examen y persona, se van sumando las marcas de ese rato
  if t in ('asistencia', 'notas') then
    k := case t when 'asistencia' then 'marca' else 'nota' end;
    vo := case when o is not null then o -> k end; vn := case when n is not null then n -> k end;
    if tg_op = 'UPDATE' and vo is not distinct from vn then return null; end if;
    al := (r ->> 'alumno_id')::uuid;
    nomal := coalesce((select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = al), al::text);
    cl := case t when 'asistencia' then (r ->> 'grupo_id') || '|' || (r ->> 'fecha') || '|' || coalesce(r ->> 'turno', 'Mañana') else r ->> 'examen_id' end;
    select a.id into prev from actividad a
      where a.tabla = t and a.clave = cl and a.user_id = uid and (a.accion = 'borrar') = (tg_op = 'DELETE')
        and coalesce(a.hasta, a.cuando) > now() - interval '20 minutes'
      order by a.id desc limit 1;
    if prev is null then
      insert into actividad (user_id, quien, rol, tabla, accion, clave, resumen, cambios, hasta)
      values (uid, quien, mirol, t, acc, cl, '…', jsonb_build_object(nomal, jsonb_build_array(vo, vn)), now()) returning id into prev;
    else
      update actividad a set hasta = now(),
        cambios = case when a.cambios ? nomal then jsonb_set(a.cambios, array[nomal], jsonb_build_array(a.cambios -> nomal -> 0, vn))
                       else a.cambios || jsonb_build_object(nomal, jsonb_build_array(vo, vn)) end
      where a.id = prev;
    end if;
    if t = 'asistencia' then
      g := (select nombre from grupos where id = (r ->> 'grupo_id')::uuid);
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Llamó lista de ' when 'editar' then 'Corrigió la lista de ' else 'Borró la lista de ' end)
        || coalesce(g, 'un grupo') || ' · ' || to_char((r ->> 'fecha')::date, 'DD/MM') || ' ' || lower(coalesce(r ->> 'turno', 'Mañana')) || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
        || coalesce(' (' || (select string_agg(c || ' ' || m, ' · ' order by array_position(array['P','T','A','J'], m))
                             from (select v -> 1 ->> 0 as m, count(*) as c from jsonb_each(a.cambios) e(kk, v) where v -> 1 ->> 0 is not null group by 1) s) || ')', '')
      where a.id = prev;
    else
      select e.nombre, gg.nombre into nom, g from examenes e left join grupos gg on gg.id = e.grupo_id where e.id = (r ->> 'examen_id')::uuid;
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Cargó notas de ' when 'editar' then 'Corrigió notas de ' else 'Borró notas de ' end)
        || coalesce(nom, 'un examen') || coalesce(' (' || g || ')', '') || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
      where a.id = prev;
    end if;
    return null;
  end if;

  -- la marca del turno de oficina sale de la entrada/salida, que ya queda anotada en "marcaciones": no se repite
  if t = 'oficina_turnos' and tg_op = 'UPDATE' and (o - 'marcado_en') = (n - 'marcado_en') then return null; end if;

  -- qué cambió
  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(n) loop
      continue when k = any(ign);
      vo := o -> k; vn := n -> k;
      continue when vo is not distinct from vn;
      if jsonb_typeof(vo) = 'object' and jsonb_typeof(vn) = 'object' then
        for k2 in select x from (select jsonb_object_keys(vo) x union select jsonb_object_keys(vn)) s loop
          if (vo -> k2) is distinct from (vn -> k2) then ch := ch || jsonb_build_object(k || '.' || k2, jsonb_build_array(vo -> k2, vn -> k2)); end if;
        end loop;
      else
        ch := ch || jsonb_build_object(k, jsonb_build_array(public.act_valor(k, vo), public.act_valor(k, vn)));
      end if;
    end loop;
    if ch = '{}'::jsonb then return null; end if;
  else
    for k in select jsonb_object_keys(r) loop
      continue when k = any(ign) or jsonb_typeof(r -> k) in ('null', 'object', 'array') or r ->> k = '';
      continue when jsonb_typeof(r -> k) = 'boolean' and r ->> k = 'false';
      continue when t = 'alumnos' and k = 'descuento' and r ->> k = '0';
      ch := ch || jsonb_build_object(k, case when tg_op = 'INSERT' then jsonb_build_array(null, public.act_valor(k, r -> k))
                                             else jsonb_build_array(public.act_valor(k, r -> k), null) end);
    end loop;
  end if;
  select string_agg(coalesce(lbl ->> split_part(x, '.', 1), split_part(x, '.', 1))
                    || case when position('.' in x) > 0 and split_part(x, '.', 1) <> 'valor' then ' ' || split_part(x, '.', 2)
                            when split_part(x, '.', 1) = 'valor' then '' else '' end, ', ')
    into campos from (select distinct case when split_part(x0, '.', 1) = 'valor' then split_part(x0, '.', 2) else x0 end as x
                      from jsonb_object_keys(ch) x0) s;

  -- de quién / de qué se trata
  nom := case t
    when 'alumnos' then coalesce(nullif(btrim(coalesce(r ->> 'nombre', '') || ' ' || coalesce(r ->> 'apellido', '')), ''), r ->> 'email')
    when 'pagos' then (select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = (r ->> 'alumno_id')::uuid)
    when 'grupos' then r ->> 'nombre'
    when 'examenes' then r ->> 'nombre'
    when 'links_inscripcion' then r ->> 'titulo'
    when 'tareas' then r ->> 'titulo'
    when 'caja_movs' then r ->> 'concepto'
    when 'perfiles' then coalesce(nullif(r ->> 'nombre', ''), r ->> 'email')
    when 'profesores' then r ->> 'nombre'
    when 'disponibilidad' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    when 'cambios' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    else (select coalesce(nullif(nombre, ''), email) from perfiles where id = nullif(r ->> 'user_id', '')::uuid) end;
  nom := coalesce(nom, '—');
  al := case t when 'alumnos' then (r ->> 'id')::uuid when 'pagos' then (r ->> 'alumno_id')::uuid end;
  f := case when r ? 'fecha' then to_char((r ->> 'fecha')::date, 'DD/MM') end;
  g := case when r ? 'grupo_id' then (select nombre from grupos where id = nullif(r ->> 'grupo_id', '')::uuid) end;

  res := case t
    when 'alumnos' then case
      when acc = 'crear' then 'Alumno nuevo: ' || nom
      when acc = 'borrar' then 'Borró al alumno ' || nom
      when ch ? 'user_id' and o ->> 'user_id' is null and current_setting('vibe.unir', true) = '1' then
        'Unió la cuenta de ' || coalesce(n ->> 'email', 'la app') || ' a ' || nom || ' (ya estaba cargado)'
      when ch ? 'estado' and n ->> 'estado' = 'baja' then 'Dio de baja a ' || nom
      when ch ? 'estado' and o ->> 'estado' = 'baja' then 'Volvió a activar a ' || nom
      when ch ? 'grupo_id' and o ->> 'grupo_id' is null then 'Asignó a ' || nom || ' al grupo ' || coalesce(g, '—')
      when ch ? 'grupo_id' then 'Cambió de grupo a ' || nom || ': ' || coalesce(ch -> 'grupo_id' ->> 0, '—') || ' → ' || coalesce(g, '—')
      else 'Editó a ' || nom || ' (' || campos || ')' end
    when 'pagos' then case acc
      when 'crear' then 'Cobró ' || act_gs((r ->> 'monto')::numeric) || ' a ' || nom || ' · ' || coalesce(r ->> 'concepto', '') || ' · ' || coalesce(r ->> 'metodo', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
        || case when coalesce((r ->> 'para_caja')::numeric, 0) > 0 then ' · ' || act_gs((r ->> 'para_caja')::numeric) || ' para la caja chica' else '' end
      when 'borrar' then 'Anuló el pago de ' || nom || ': ' || act_gs((r ->> 'monto')::numeric) || ' · ' || coalesce(r ->> 'concepto', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
      else 'Editó el pago de ' || nom || ' (recibo N° ' || coalesce(r ->> 'nro', '') || '): ' || campos end
    when 'examenes' then case acc when 'crear' then 'Creó el examen ' || nom || coalesce(' (' || g || ')', '')
      when 'borrar' then 'Borró el examen ' || nom || coalesce(' (' || g || ')', '') else 'Editó el examen ' || nom || ': ' || campos end
    when 'grupos' then case acc when 'crear' then 'Creó el grupo ' || nom when 'borrar' then 'Borró el grupo ' || nom else 'Editó el grupo ' || nom || ': ' || campos end
    when 'links_inscripcion' then case acc when 'crear' then 'Creó el link de inscripción ' || nom when 'borrar' then 'Borró el link de inscripción ' || nom
      else 'Editó el link de inscripción ' || nom || ': ' || campos end
    when 'oficina_turnos' then case
      when acc = 'crear' and r ->> 'estado' = 'pendiente' and (r ->> 'user_id')::uuid = uid then 'Pidió el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'crear' then 'Asignó a ' || nom || ' el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'borrar' then 'Quitó a ' || nom || ' del turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null and (r ->> 'user_id')::uuid = uid then 'Marcó su turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null then 'Marcó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'asignado' then 'Aprobó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      else 'Editó el turno de ' || nom || ' (' || f || '): ' || campos end
    when 'tareas' then case
      when acc = 'crear' then 'Anotó la tarea: ' || nom
      when acc = 'borrar' then 'Borró la tarea: ' || nom
      when ch ? 'hecha' and (n ->> 'hecha')::boolean then 'Hizo la tarea: ' || nom
      when ch ? 'hecha' then 'Volvió a abrir la tarea: ' || nom
      else 'Editó la tarea ' || nom || ' (' || campos || ')' end
    when 'cambios' then case
      when acc = 'crear' then 'Pidió cambio de clase: ' || coalesce(g, '') || ' · ' || coalesce(f, '') || ' ' || lower(coalesce(r ->> 'turno', ''))
      when acc = 'borrar' then 'Borró el pedido de cambio de ' || nom
      when ch ? 'estado' and n ->> 'estado' = 'aprobado' then 'Aprobó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      else 'Editó el pedido de cambio de ' || nom || ': ' || campos end
    when 'perfiles' then case
      when acc = 'crear' then 'Creó la cuenta de ' || nom
      when acc = 'borrar' then 'Borró la cuenta de ' || nom
      when ch ? 'rol' then 'Cambió el rol de ' || nom || ': ' || coalesce(o ->> 'rol', '') || ' → ' || coalesce(n ->> 'rol', '')
      when ch ? 'activo' and not (n ->> 'activo')::boolean then 'Quitó el acceso a ' || nom
      when ch ? 'activo' then 'Devolvió el acceso a ' || nom
      else 'Editó la cuenta de ' || nom || ': ' || campos end
    when 'profesores' then case acc when 'crear' then 'Sumó al profe ' || nom || ' al plantel' when 'borrar' then 'Borró al profe ' || nom || ' del plantel'
      else 'Editó al profe ' || nom || ': ' || campos end
    when 'disponibilidad' then case
      when (select user_id from profesores where id = (r ->> 'profesor_id')::uuid) = uid then 'Cargó su disponibilidad (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'oficina_disp' then case
      when (r ->> 'user_id')::uuid = uid then 'Cargó su disponibilidad de oficina (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de oficina de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'marcaciones' then case
      when acc = 'borrar' then 'Borró las horas de ' || nom || ' del ' || f || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'corregido_en') is not null and (n ->> 'corregido_en') is distinct from (o ->> 'corregido_en') then
        (case when acc = 'crear' then 'Cargó ' else 'Corrigió ' end)
        || case when (r ->> 'user_id')::uuid = uid then 'sus horas' else 'las horas de ' || nom end
        || ' del ' || f || ' (' || lower(r ->> 'turno') || '): '
        || coalesce(nullif(concat_ws(', ', public.act_hora_cambio(o, n, 'entrada'), public.act_hora_cambio(o, n, 'salida')), ''), 'sin cambios de hora')
        || coalesce(' · “' || nullif(n ->> 'motivo', '') || '”', '')
      when (n ->> 'salida_marcada') is not null and (o ->> 'salida_marcada') is null then
        'Marcó su salida: ' || public.hora_py((n ->> 'salida')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'entrada_marcada') is not null and (o ->> 'entrada_marcada') is null then
        'Marcó su entrada: ' || public.hora_py((n ->> 'entrada')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      else 'Editó las horas de ' || nom || ' (' || f || '): ' || coalesce(campos, '') end
    when 'caja_movs' then case
      when acc = 'crear' and r ->> 'pago_id' is not null then 'Apartó ' || act_gs((r ->> 'monto')::numeric) || ' para la caja chica: ' || nom
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' and r ->> 'categoria' = 'cuotas' then
        'Apartó ' || act_gs((r ->> 'monto')::numeric) || ' de las cuotas para la caja chica'
        || coalesce(' (' || (r ->> 'alumnos') || ' alumno' || case when r ->> 'alumnos' = '1' then '' else 's' end || ' × ' || act_gs((r ->> 'por_alumno')::numeric) || ')', '')
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' then 'Entró a la caja chica ' || act_gs((r ->> 'monto')::numeric) || ': ' || nom
      when acc = 'crear' and r ->> 'tipo' = 'gasto' then 'Pagó ' || act_gs((r ->> 'monto')::numeric) || ' de la caja chica: ' || nom
      when acc = 'crear' then 'Contó la caja chica: había ' || act_gs((r ->> 'contado')::numeric)
        || case when (r ->> 'monto')::bigint = 0 then ' (coincide con la app)' when (r ->> 'monto')::bigint < 0 then ' (faltaban ' || act_gs(-(r ->> 'monto')::numeric) || ')'
                else ' (sobraban ' || act_gs((r ->> 'monto')::numeric) || ')' end
      when acc = 'borrar' and r ->> 'tipo' = 'arqueo' then 'Borró de la caja chica el arqueo del ' || f
      when acc = 'borrar' then 'Borró de la caja chica: ' || act_gs((r ->> 'monto')::numeric) || ' · ' || nom || ' (' || f || ')'
      else 'Editó un movimiento de la caja chica (' || nom || '): ' || coalesce(campos, '') end
    when 'oficina_montos' then 'Cambió el pago por turno de ' || nom
    when 'config' then 'Cambió los ajustes: ' || coalesce(campos, '')
    else initcap(acc) || ' en ' || t end;

  insert into actividad (user_id, quien, rol, tabla, accion, clave, alumno_id, resumen, cambios)
  values (uid, quien, mirol, t, acc, coalesce(r ->> 'id', r ->> 'clave', r ->> 'user_id'), al, coalesce(res, initcap(acc) || ' en ' || t), ch);
  return null;
exception when others then
  -- el registro nunca debe trabar el trabajo de nadie
  raise warning 'actividad_anotar(%): %', t, sqlerrm;
  return null;
end $$;

-- ============ avisos para marcar la clase (supabase/push-marcar.sql) ============
-- Avisos al celular para que los profes marquen su clase:
--   al empezar (8:00 / 13:30): "Empieza tu clase… marcá tu entrada" (solo si todavía no la marcó)
--   al terminar (12:00 / 17:30): "Terminó tu clase… marcá tu salida" (solo si no la marcó; si tampoco marcó la entrada, se lo dice)
-- Les llega a quien da la clase: el profe del horario, o el que pidió el cambio (si no se lo rechazaron).
-- Se activan o apagan en Ajustes → Avisos al celular (config.general.push.prEntrada / prSalida; vienen activados).
-- Lo usa la función "push" (modo auto, cada 15 minutos) con la clave de servicio.
create or replace function public.push_marcar(tipo text, f date)
returns table (endpoint text, keys jsonb, titulo text, cuerpo text)
language plpgsql stable security definer set search_path = public as $$
declare cfg jsonb; t text; ent boolean;
begin
  if tipo not in ('entrada_m', 'entrada_t', 'salida_m', 'salida_t') then raise exception 'Tipo de aviso no válido'; end if;
  ent := tipo like 'entrada%';
  t := case when right(tipo, 1) = 'm' then 'Mañana' else 'Tarde' end;
  select coalesce(c.valor -> 'push', '{}'::jsonb) into cfg from config c where c.clave = 'general';
  if not coalesce((coalesce(cfg, '{}'::jsonb) ->> (case when ent then 'prEntrada' else 'prSalida' end))::boolean, true) then return; end if;
  return query
  with cl as (
    select c.materia, c.tema, g.nombre as grupo, g.orden,
      coalesce((select x.profesor_id from cambios x
                 where x.grupo_id = c.grupo_id and x.fecha = c.fecha and x.turno = c.turno and x.estado <> 'rechazado'
                 order by x.estado = 'aprobado' desc, x.creado desc limit 1), c.profesor_id) as prof
    from clases c join grupos g on g.id = c.grupo_id and g.activo
    where c.fecha = f and c.turno = t and coalesce(c.materia, '') not in ('', 'examen')),
  pr as (
    select p.user_id,
      string_agg(public.mat_nombre(cl.materia) || coalesce(' (' || nullif(btrim(cl.tema), '') || ')', '') || ' en ' || cl.grupo, ' · '
                 order by cl.orden, cl.grupo) as txt
    from cl join profesores p on p.id = cl.prof and p.activo and p.user_id is not null
    group by p.user_id),
  pm as (
    select pr.user_id, pr.txt, m.entrada, m.salida
    from pr left join marcaciones m on m.user_id = pr.user_id and m.fecha = f and m.turno = t)
  select s.endpoint, s.keys,
    case when ent then 'Empieza tu clase ⏰'
         when pm.entrada is null then 'Te faltó marcar tu clase ✋'
         else 'Terminó tu clase ✅' end,
    case when ent then pm.txt || ', ' || (case when t = 'Mañana' then '8:00' else '13:30' end)
                       || '. No te olvides de marcar tu entrada en la app y de llamar lista.'
         when pm.entrada is null then pm.txt || ': no marcaste la entrada ni la salida. Cargalas en la app, en “Tus entradas y salidas”.'
         else pm.txt || '. No te olvides de marcar tu salida en la app.' end
  from pm join push_subs s on s.user_id = pm.user_id
  where (ent and pm.entrada is null) or (not ent and pm.salida is null);
end $$;
revoke all on function public.push_marcar(text, date) from public, anon, authenticated;
grant execute on function public.push_marcar(text, date) to service_role;

-- ============ horas de clase de cada grupo (supabase/horas-grupo.sql) ============
-- Horas de clase de cada grupo: a qué hora empieza y termina la mañana y la tarde (Editar grupo → Horas de clase).
--   grupos.horas = {"Mañana": {"ini": "08:00", "fin": "12:00"}, "Tarde": {"ini": "14:00", "fin": "18:00"}}
--   Si un grupo no tiene horas cargadas: mañana 8:00 a 12:00 y tarde 13:30 a 17:30 (como siempre).
-- Se usan en: la imagen del horario (profes y alumnos), el mensaje a cada profe, los avisos al celular
-- (noche, mañana, marcar entrada y salida) y desde qué hora se puede evaluar la clase.
-- Se corre una vez en Supabase → SQL Editor (se puede volver a correr).

alter table public.grupos add column if not exists horas jsonb not null default '{}'::jsonb;

-- "00:00".."23:59": hora válida
create or replace function public.hora_ok(v text) returns boolean
language sql immutable as $$ select coalesce(v, '') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' $$;

-- solo turnos Mañana / Tarde, cada uno con ini y fin válidos y el fin después del inicio
create or replace function public.horas_validas(h jsonb) returns boolean
language sql immutable as $$
  select jsonb_typeof(h) = 'object' and not exists (
    select 1 from jsonb_each(h) e
    where case when e.key not in ('Mañana', 'Tarde') or jsonb_typeof(e.value) <> 'object' then true
               when not public.hora_ok(e.value ->> 'ini') or not public.hora_ok(e.value ->> 'fin') then true
               else (e.value ->> 'ini')::time >= (e.value ->> 'fin')::time end)
$$;
alter table public.grupos drop constraint if exists grupos_horas_ok;
alter table public.grupos add constraint grupos_horas_ok check (public.horas_validas(horas));

-- hora de inicio (o de fin) de un turno según las horas del grupo; si no hay, las de siempre
create or replace function public.hora_turno(h jsonb, t text, fin boolean default false) returns time
language sql immutable as $$
  select case when public.hora_ok(h -> t ->> (case when fin then 'fin' else 'ini' end)) then (h -> t ->> (case when fin then 'fin' else 'ini' end))::time
              when t = 'Tarde' then (case when fin then time '17:30' else time '13:30' end)
              else (case when fin then time '12:00' else time '08:00' end) end
$$;

-- Se puede evaluar una clase desde que empieza (a la hora de su grupo) hasta el día siguiente a la noche
create or replace function public.eval_abierta(f date, t text, g uuid) returns boolean
language sql stable set search_path = public as $$
  select (now() at time zone 'UTC' - interval '3 hours') >= f + public.hora_turno((select gr.horas from grupos gr where gr.id = g), t)
     and public.hoy_py() <= f + 1
$$;
revoke execute on function public.eval_abierta(date, text, uuid) from public, anon;

-- Lo que ve el alumno al abrir el link: ahora con la hora de inicio de cada clase
create or replace function public.eval_info(tk text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('grupo', g.nombre, 'fecha', l.fecha, 'cerrada', public.hoy_py() > l.fecha + 1,
    'clases', coalesce((select json_agg(json_build_object('id', c.id, 'turno', c.turno, 'materia', c.materia, 'tema', c.tema,
                          'abierta', public.eval_abierta(c.fecha, c.turno, c.grupo_id), 'hora', to_char(public.hora_turno(g.horas, c.turno), 'FMHH24:MI'), 'lista', x.presentes > 0, 'llena', x.presentes > 0 and x.resp >= x.presentes)
                          order by (c.turno = 'Tarde'))
                        from clases c
                        cross join lateral (select (select count(*) from asistencia a where a.grupo_id = c.grupo_id and a.fecha = c.fecha
                                                      and a.turno = c.turno and a.marca in ('P', 'T')) as presentes,
                                                   (select count(*) from evaluaciones e where e.clase_id = c.id) as resp) x
                        where c.grupo_id = l.grupo_id and c.fecha = l.fecha
                          and ((c.materia is not null and c.materia <> 'examen') or (c.materia is null and c.dictada_por is not null))), '[]'::json))
  from eval_links l join grupos g on g.id = l.grupo_id where l.token = tk
$$;

-- Guardar una evaluación (igual que antes, con la hora del grupo)
create or replace function public.evaluar(tk text, cid uuid, general int, entendio int, puntual text, dudas text, termino text, comentario text)
returns void language plpgsql security definer set search_path = public as $$
declare l eval_links; c clases; tope int;
begin
  select * into l from eval_links where token = tk;
  if not found then raise exception 'Este link de evaluación no es válido'; end if;
  select * into c from clases where id = cid and grupo_id = l.grupo_id and fecha = l.fecha;
  if not found then raise exception 'Esa clase no corresponde a este link'; end if;
  if not public.eval_abierta(c.fecha, c.turno, c.grupo_id) then raise exception 'Esta clase todavía no empezó o ya cerró la evaluación'; end if;
  select count(*) into tope from asistencia a where a.grupo_id = c.grupo_id and a.fecha = c.fecha and a.turno = c.turno and a.marca in ('P', 'T');
  if tope = 0 then raise exception 'Todavía no se llamó lista de esta clase: la evaluación se habilita cuando el profe la llama'; end if;
  if (select count(*) from evaluaciones e where e.clase_id = cid) >= tope then raise exception 'Ya respondieron todos los presentes de esta clase'; end if;
  insert into evaluaciones (clase_id, general, entendio, puntual, dudas, termino, comentario)
  values (cid, general, entendio, nullif(puntual, ''), nullif(dudas, ''), nullif(termino, ''), nullif(left(btrim(coalesce(comentario, '')), 600), ''));
end $$;

-- Avisos de la noche y de la mañana: con la hora de inicio de cada grupo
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
                     || to_char(public.hora_turno(g.horas, c.turno), 'FMHH24:MI'), ' · ' order by public.hora_turno(g.horas, c.turno), g.orden, g.nombre) as txt
        from clases c
        join grupos g on g.id = c.grupo_id and g.activo
        join profesores p on p.id = c.profesor_id and p.activo and p.user_id is not null
        where c.fecha = f and coalesce(c.materia, '') not in ('', 'examen')
        group by p.user_id)
      select s.endpoint, s.keys,
        case when tipo = 'noche' then 'Mañana das clase 📚' else 'Hoy das clase ☀️' end,
        case when tipo = 'noche' then dia || ': ' || cl.txt || '. Acordate de llamar lista desde la app.'
             else cl.txt || '. ¡Buena clase! No te olvides de llamar lista.' end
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
    return query
      select s.endpoint, s.keys,
        case when actualizado then 'Se actualizó tu horario 📅' else 'Ya está tu horario de la semana 📅' end,
        'Semana del ' || to_char(w.lunes, 'FMDD/FMMM') || ' al ' || to_char(w.lunes + 6, 'FMDD/FMMM') || ': mirá en la app qué materia y qué tema tenés cada día.'
      from alumnos a
      join grupos g on g.id = a.grupo_id and g.activo
      join push_subs s on s.user_id = a.user_id
      where a.estado = 'activo'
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

-- Avisos para marcar la clase, con las horas de cada grupo (lo llama la función "push" cada 15 minutos con la hora de Paraguay):
--   entrada: desde que empieza la clase y hasta 1 hora después → "Empieza tu clase… marcá tu entrada" (si no la marcó)
--   salida:  desde que termina y hasta 1 h 30 después → "Terminó tu clase… marcá tu salida" (si no la marcó; si tampoco
--            marcó la entrada, se lo dice)
-- Les llega a quien da la clase: el profe del horario, o el que pidió el cambio (si no se lo rechazaron).
-- Cada aviso sale una sola vez por profe, día, turno y tipo (queda anotado en push_log).
-- Se activan o apagan en Ajustes → Avisos al celular (config.general.push.prEntrada / prSalida; vienen activados).
-- (push_marcar(tipo, f), el de las horas fijas, ya no lo usa la función push.)
create or replace function public.push_marcar_ahora(f date, m int)
returns table (endpoint text, keys jsonb, titulo text, cuerpo text, aviso text)
language plpgsql volatile security definer set search_path = public as $$
declare cfg jsonb; pe boolean; ps boolean;
begin
  select coalesce(c.valor -> 'push', '{}'::jsonb) into cfg from config c where c.clave = 'general';
  cfg := coalesce(cfg, '{}'::jsonb);
  pe := coalesce((cfg ->> 'prEntrada')::boolean, true);
  ps := coalesce((cfg ->> 'prSalida')::boolean, true);
  if not pe and not ps then return; end if;
  return query
  with cl as (
    select c.turno, c.materia, c.tema, g.nombre as grupo, g.orden,
      (extract(epoch from public.hora_turno(g.horas, c.turno)) / 60)::int as ini,
      (extract(epoch from public.hora_turno(g.horas, c.turno, true)) / 60)::int as fin,
      to_char(public.hora_turno(g.horas, c.turno), 'FMHH24:MI') as hora,
      coalesce((select x.profesor_id from cambios x
                 where x.grupo_id = c.grupo_id and x.fecha = c.fecha and x.turno = c.turno and x.estado <> 'rechazado'
                 order by x.estado = 'aprobado' desc, x.creado desc limit 1), c.profesor_id) as prof
    from clases c join grupos g on g.id = c.grupo_id and g.activo
    where c.fecha = f and coalesce(c.materia, '') not in ('', 'examen')),
  ev as (
    select 'entrada'::text as k, cl.* from cl where pe and m >= cl.ini and m < cl.ini + 60
    union all
    select 'salida'::text, cl.* from cl where ps and m >= cl.fin and m < cl.fin + 90),
  pr as (
    select ev.k, ev.turno, p.user_id,
      string_agg(public.mat_nombre(ev.materia) || coalesce(' (' || nullif(btrim(ev.tema), '') || ')', '') || ' en ' || ev.grupo
                 || case when ev.k = 'entrada' then ', ' || ev.hora else '' end, ' · ' order by ev.ini, ev.orden, ev.grupo) as txt
    from ev join profesores p on p.id = ev.prof and p.activo and p.user_id is not null
    group by ev.k, ev.turno, p.user_id),
  pend as (
    select pr.k, pr.turno, pr.user_id, pr.txt, mk.entrada as ent_marcada,
      'marcar|' || pr.k || '|' || f || '|' || pr.turno || '|' || pr.user_id as clave
    from pr left join marcaciones mk on mk.user_id = pr.user_id and mk.fecha = f and mk.turno = pr.turno
    where (pr.k = 'entrada' and mk.entrada is null) or (pr.k = 'salida' and mk.salida is null)),
  nuevo as (
    insert into push_log (clave) select pend.clave from pend on conflict do nothing returning push_log.clave)
  select s.endpoint, s.keys,
    case when pend.k = 'entrada' then 'Empieza tu clase ⏰'
         when pend.ent_marcada is null then 'Te faltó marcar tu clase ✋'
         else 'Terminó tu clase ✅' end,
    case when pend.k = 'entrada' then pend.txt || '. No te olvides de marcar tu entrada en la app y de llamar lista.'
         when pend.ent_marcada is null then pend.txt || ': no marcaste la entrada ni la salida. Cargalas en la app, en “Tus entradas y salidas”.'
         else pend.txt || '. No te olvides de marcar tu salida en la app.' end,
    pend.k
  from pend join nuevo on nuevo.clave = pend.clave
  join push_subs s on s.user_id = pend.user_id;
end $$;
revoke all on function public.push_marcar_ahora(date, int) from public, anon, authenticated;
grant execute on function public.push_marcar_ahora(date, int) to service_role;

-- ============ simulacros del ingreso (supabase/simulacros.sql) ============
-- =====================================================================
--  Simulacros del examen de ingreso (24/11/2026)
--  Al final del cursillo (o antes del repaso) los grupos rinden un simulacro con los 5 exámenes del ingreso:
--  1 Álgebra y Aritmética · 2 Geometría (plana y del espacio) · 3 Trigonometría · 4 Cálculo · 5 Física.
--  Cada examen vale 20 puntos; ingresa quien suma 60 de 100.
--  Cada examen del simulacro es un examen común a los grupos que lo rinden (una fila por grupo en "examenes",
--  con los permisos de siempre y el mismo "comun"), marcado con "simulacro" y su número "sim_n".
--  Las notas se cargan como en cualquier examen (a mano o con la cámara); la app suma los puntos, arma el
--  ranking y lo exporta (Excel y PDF).
--  Se corre una vez en Supabase → SQL Editor (se puede volver a correr). También está al final de schema.sql.
-- =====================================================================
create table if not exists public.simulacros (
  id          uuid primary key default gen_random_uuid(),
  nombre      text not null check (btrim(nombre) <> ''),
  creado_por  uuid default auth.uid() references auth.users(id) on delete set null,
  creado      timestamptz not null default now()
);
alter table public.simulacros enable row level security;

alter table public.examenes add column if not exists simulacro uuid references public.simulacros(id) on delete cascade;
alter table public.examenes add column if not exists sim_n smallint check (sim_n between 1 and 9);
create index if not exists examenes_simulacro_idx on public.examenes(simulacro) where simulacro is not null;

-- Lo ve quien ve al menos uno de sus exámenes (dirección, oficina, y profes y alumnos de esos grupos).
drop policy if exists simulacros_ver on public.simulacros;
create policy simulacros_ver on public.simulacros for select to authenticated
  using (public.es_staff() or exists (select 1 from public.examenes e where e.simulacro = simulacros.id));
-- Solo la dirección lo borra (se borran sus exámenes y notas). Crear, cambiar el nombre y sumar grupos: con las funciones de abajo.
drop policy if exists simulacros_borrar on public.simulacros;
create policy simulacros_borrar on public.simulacros for delete to authenticated using (public.es_admin());
revoke all on public.simulacros from anon, authenticated;
grant select, delete on public.simulacros to authenticated;

-- Iniciar un simulacro (dirección y oficina): nombre, grupos que lo rinden y sus exámenes
--   exs = [{"materia": "Álgebra y Aritmética", "fecha": "2026-11-30"}, …]  (en orden; 20 puntos cada uno)
-- Cada examen se llama "<simulacro> · <materia>". Devuelve el id del simulacro.
create or replace function public.crear_simulacro(nom text, gids uuid[], exs jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare sid uuid; x jsonb; n int := 0; c uuid; m text;
begin
  if not public.es_staff() then raise exception 'Solo la dirección y la oficina pueden iniciar un simulacro'; end if;
  nom := btrim(coalesce(nom, ''));
  if nom = '' then raise exception 'Poné un nombre al simulacro'; end if;
  gids := array(select distinct u from unnest(coalesce(gids, '{}'::uuid[])) u where u is not null);
  if coalesce(array_length(gids, 1), 0) = 0 then raise exception 'Elegí al menos un grupo'; end if;
  if exists (select 1 from unnest(gids) u where not exists (select 1 from grupos g where g.id = u)) then raise exception 'Uno de los grupos no existe'; end if;
  if jsonb_typeof(exs) is distinct from 'array' or jsonb_array_length(exs) not between 1 and 9 then raise exception 'El simulacro tiene que tener entre 1 y 9 exámenes'; end if;
  insert into simulacros (nombre) values (nom) returning id into sid;
  for x in select v from jsonb_array_elements(exs) v loop
    n := n + 1; c := gen_random_uuid();
    m := btrim(coalesce(x ->> 'materia', ''));
    if m = '' then raise exception 'Falta el nombre del examen %', n; end if;
    insert into examenes (grupo_id, nombre, materia, fecha, maximo, comun, simulacro, sim_n)
      select u, nom || ' · ' || m, m, nullif(x ->> 'fecha', '')::date, 20, c, sid, n from unnest(gids) u;
  end loop;
  return sid;
end $$;
revoke all on function public.crear_simulacro(text, uuid[], jsonb) from public, anon;
grant execute on function public.crear_simulacro(text, uuid[], jsonb) to authenticated;

-- Sumar grupos a un simulacro ya iniciado (dirección y oficina): les crea los mismos exámenes
-- (mismo nombre, fecha, puntaje y clave de la cámara). Devuelve cuántos exámenes creó.
create or replace function public.simulacro_grupos(sid uuid, gids uuid[]) returns int
language plpgsql security definer set search_path = public as $$
declare cnt int;
begin
  if not public.es_staff() then raise exception 'Solo la dirección y la oficina pueden sumar grupos'; end if;
  if not exists (select 1 from simulacros s where s.id = sid) then raise exception 'El simulacro no existe'; end if;
  if exists (select 1 from unnest(coalesce(gids, '{}'::uuid[])) u where not exists (select 1 from grupos g where g.id = u)) then raise exception 'Uno de los grupos no existe'; end if;
  with modelo as (
    select distinct on (e.sim_n) e.* from examenes e where e.simulacro = sid order by e.sim_n, e.creado),
  nuevos as (
    insert into examenes (grupo_id, nombre, materia, fecha, maximo, comun, simulacro, sim_n)
    select u, m.nombre, m.materia, m.fecha, m.maximo, m.comun, m.simulacro, m.sim_n
    from modelo m cross join (select distinct u from unnest(gids) u) g(u)
    where not exists (select 1 from examenes x where x.simulacro = sid and x.sim_n = m.sim_n and x.grupo_id = g.u)
    returning id, comun),
  claves as (
    insert into examen_claves (examen_id, formato, preguntas, opciones, claves)
    select nv.id, kk.formato, kk.preguntas, kk.opciones, kk.claves
    from nuevos nv
    join lateral (select kc.* from examen_claves kc join examenes x on x.id = kc.examen_id
                  where x.comun = nv.comun order by kc.editado_en desc limit 1) kk on true
    returning 1)
  select count(*) into cnt from nuevos;
  return cnt;
end $$;
revoke all on function public.simulacro_grupos(uuid, uuid[]) from public, anon;
grant execute on function public.simulacro_grupos(uuid, uuid[]) to authenticated;

-- Cambiar el nombre del simulacro (dirección y oficina): también el de sus exámenes ("<simulacro> · <materia>")
create or replace function public.simulacro_renombrar(sid uuid, nom text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.es_staff() then raise exception 'Solo la dirección y la oficina pueden cambiar el nombre'; end if;
  nom := btrim(coalesce(nom, ''));
  if nom = '' then raise exception 'Poné un nombre al simulacro'; end if;
  update simulacros set nombre = nom where id = sid;
  if not found then raise exception 'El simulacro no existe'; end if;
  update examenes set nombre = nom || ' · ' || coalesce(nullif(btrim(materia), ''), 'Examen ' || sim_n) where simulacro = sid;
end $$;
revoke all on function public.simulacro_renombrar(uuid, text) from public, anon;
grant execute on function public.simulacro_renombrar(uuid, text) to authenticated;

-- ============ materias de todos los cursos (supabase/materias.sql) ============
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

-- ============ publicar el horario solo para alumnos (supabase/publicar-alumnos.sql) ============
-- =====================================================================
--  Publicar el horario solo para los alumnos (29/11/2026)
--  Pedido de Guido: mandar a los alumnos su horario (materia y tema de cada día) aunque los profes todavía no
--  estén listos, y después terminar el de los profes.
--  · publicar_alumnos(sem): publica el último borrador con las clases SIN profe. Los alumnos lo ven en Mi horario
--    (como siempre, sin profes) y reciben los recordatorios; los profes todavía no ven nada de esa semana.
--  · publicar_horario(sem): igual que antes (con los profes). Se puede usar después de publicar para alumnos.
--  · Avisos al celular al publicar: a los profes solo con el horario completo; a los alumnos solo de los grupos
--    cuyo horario salió o cambió en esa publicación ("Ya está tu horario" / "Se actualizó tu horario").
--  · Retirar la publicación quita también la de alumnos.
--  Se corre una vez en Supabase → SQL Editor (se puede volver a correr). También está al final de schema.sql.
-- =====================================================================
alter table public.semanas add column if not exists publicada_alumnos timestamptz;                  -- última vez que se publicó solo para alumnos
alter table public.semanas add column if not exists aviso_alumnos jsonb not null default '{}'::jsonb; -- {grupo_id: 'nuevo' | 'cambio'} de la última publicación

-- Huella de lo que ve cada grupo esa semana (materia y tema por día y turno), para saber a quién avisar
create or replace function public.huella_alumnos(l date) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(x.grupo_id, x.h), '{}'::jsonb) from (
    select c.grupo_id::text as grupo_id,
           md5(string_agg(c.fecha || '|' || c.turno || '|' || coalesce(c.materia, '') || '|' || coalesce(c.tema, ''), ',' order by c.fecha, c.turno)) as h
    from clases c where c.fecha between l and l + 6 and coalesce(c.materia, '') <> '' group by c.grupo_id) x
$$;
revoke all on function public.huella_alumnos(date) from public, anon, authenticated;

-- Publicar (común a las dos formas): con_profes = false deja las clases sin profe
create or replace function public.publicar_semana(sem uuid, con_profes boolean) returns int
language plpgsql security definer set search_path = public as $$
declare w semanas; h jsonb; g record; s jsonb; f date; code text; ex text; n int := 0; antes jsonb; despues jsonb;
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
      ex := null;
      select m.extra->>(s->>'day') into ex from materias_semana m where m.semana_id = sem and m.grupo_id::text = g.key;
      ex := coalesce(ex, '-');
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

-- Publicar el horario completo (profes y alumnos), como siempre
create or replace function public.publicar_horario(sem uuid) returns int
language sql security definer set search_path = public as $$ select public.publicar_semana(sem, true) $$;
revoke all on function public.publicar_horario(uuid) from public, anon;
grant execute on function public.publicar_horario(uuid) to authenticated;

-- Publicar solo para alumnos (las clases quedan sin profe hasta publicar el horario completo)
create or replace function public.publicar_alumnos(sem uuid) returns int
language sql security definer set search_path = public as $$ select public.publicar_semana(sem, false) $$;
revoke all on function public.publicar_alumnos(uuid) from public, anon;
grant execute on function public.publicar_alumnos(uuid) to authenticated;

-- Retirar: también la publicación para alumnos
create or replace function public.despublicar_horario(sem uuid) returns json
language plpgsql security definer set search_path = public as $$
declare w semanas; nq int; nr int;
begin
  if not public.es_admin() then raise exception 'Solo la dirección retira el horario'; end if;
  select * into w from semanas where id = sem;
  if not found then raise exception 'No existe la semana'; end if;
  delete from clases c where c.fecha between w.lunes and w.lunes + 6 and c.dictada_por is null
    and c.nota_profe is null and c.notas_alumnos = '{}'::jsonb
    and not exists (select 1 from evaluaciones e where e.clase_id = c.id)
    and not exists (select 1 from asistencia a where a.grupo_id = c.grupo_id and a.fecha = c.fecha and a.turno = c.turno);
  get diagnostics nq = row_count;
  select count(*) into nr from clases c where c.fecha between w.lunes and w.lunes + 6;
  update semanas set publicada = null, publicada_alumnos = null, aviso_alumnos = '{}'::jsonb where id = sem;
  return json_build_object('quitadas', nq, 'quedan', nr);
end $$;

-- Avisos al publicar: profes solo con el horario completo; alumnos solo de los grupos que cambiaron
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
                     || to_char(public.hora_turno(g.horas, c.turno), 'FMHH24:MI'), ' · ' order by public.hora_turno(g.horas, c.turno), g.orden, g.nombre) as txt
        from clases c
        join grupos g on g.id = c.grupo_id and g.activo
        join profesores p on p.id = c.profesor_id and p.activo and p.user_id is not null
        where c.fecha = f and coalesce(c.materia, '') not in ('', 'examen')
        group by p.user_id)
      select s.endpoint, s.keys,
        case when tipo = 'noche' then 'Mañana das clase 📚' else 'Hoy das clase ☀️' end,
        case when tipo = 'noche' then dia || ': ' || cl.txt || '. Acordate de llamar lista desde la app.'
             else cl.txt || '. ¡Buena clase! No te olvides de llamar lista.' end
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

-- ============================================================
-- descuentos-mes.sql
-- ============================================================
-- VIBE · descuentos y cuotas por mes (03/12/2026)
-- 1. descuento_monto: descuento fijo en guaraníes que se resta de cada cuota mensual (no de la matrícula).
--    Reemplaza al descuento en % (que queda para los alumnos que ya lo tenían).
-- 2. ajustes: cambios de una cuota puntual del alumno, por grupo y por ítem del plan de pagos:
--    {"<grupo_id>": {"<item_id>": {"cuota": 300000, "desc": 50000, "motivo": "..."}}}
--    "cuota" reemplaza el monto de ese mes y "desc" el descuento de ese mes; lo que no está, sale de lo normal.
-- 3. actividad_anotar: nombres claros para los campos nuevos.

alter table public.alumnos add column if not exists descuento_monto bigint not null default 0;
alter table public.alumnos drop constraint if exists alumnos_descuento_monto_ok;
alter table public.alumnos add constraint alumnos_descuento_monto_ok check (descuento_monto >= 0);
alter table public.alumnos add column if not exists ajustes jsonb not null default '{}'::jsonb;

create or replace function public.ajustes_validos(j jsonb) returns boolean
language plpgsql immutable as $$
declare g record; i record; k text; v jsonb;
begin
  if j is null or jsonb_typeof(j) <> 'object' then return false; end if;
  for g in select * from jsonb_each(j) loop
    if jsonb_typeof(g.value) <> 'object' then return false; end if;
    for i in select * from jsonb_each(g.value) loop
      if jsonb_typeof(i.value) <> 'object' or i.value = '{}'::jsonb then return false; end if;
      for k, v in select * from jsonb_each(i.value) loop
        if k in ('cuota', 'desc') then
          if jsonb_typeof(v) <> 'number' then return false; end if;
          if (v #>> '{}')::numeric < 0 or (v #>> '{}')::numeric <> trunc((v #>> '{}')::numeric) or (v #>> '{}')::numeric > 100000000 then return false; end if;
        elsif k = 'motivo' then
          if jsonb_typeof(v) <> 'string' or length(v #>> '{}') > 200 then return false; end if;
        else
          return false;
        end if;
      end loop;
    end loop;
  end loop;
  return true;
end $$;

alter table public.alumnos drop constraint if exists alumnos_ajustes_ok;
alter table public.alumnos add constraint alumnos_ajustes_ok check (public.ajustes_validos(ajustes));

create or replace function public.actividad_anotar() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  t text := tg_table_name;
  o jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  n jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  r jsonb;
  acc text := case tg_op when 'INSERT' then 'crear' when 'UPDATE' then 'editar' else 'borrar' end;
  ign text[] := array['id', 'creado', 'act', 'por', 'registrado_por', 'nro', 'ficha_fecha', 'aviso_enviado', 'resuelto_por', 'resuelto_en',
                      'hecha_por', 'hecha_en', 'creado_por', 'editado_por', 'editado', 'enviado_en', 'actualizado', 'generado', 'clave',
                      'entrada_marcada', 'salida_marcada', 'corregido_por', 'corregido_en', 'pago_id', 'coincide_id', 'pidio_acceso'];
  lbl jsonb := '{
    "nombre":"Nombre","apellido":"Apellido","ci":"Cédula","fecha_nac":"Fecha de nacimiento","tel":"Teléfono","ciudad":"Ciudad",
    "colegio":"Colegio","encargado":"Encargado","encargado_tel":"Tel. del encargado","programa":"Curso","ficha":"Ficha",
    "ficha_completa":"Ficha completa","grupo_id":"Grupo","estado":"Estado","descuento":"Descuento %","descuento_monto":"Descuento por cuota","ajustes":"Ajuste de cuotas","cuota_especial":"Cuota especial",
    "mat_exonerada":"Matrícula exonerada","obs":"Observaciones","email":"Correo","user_id":"Persona","link_id":"Link de inscripción",
    "alumno_id":"Alumno","item":"Ítem","concepto":"Concepto","monto":"Monto","fecha":"Fecha","metodo":"Forma de pago",
    "horario":"Horario","inicio":"Inicio","fin":"Fin","activo":"Activo","plan":"Plan de pagos","dias":"Días","prioridad":"Prioridad",
    "orden":"Orden","descripcion":"Descripción","materia":"Materia","maximo":"Puntaje máximo","codigo":"Código","titulo":"Título",
    "turno":"Turno","motivo":"Motivo","marcado_en":"Marcado","detalle":"Detalle","categoria":"Categoría","urgente":"Urgente",
    "vence":"Fecha límite","para":"Para","hecha":"Hecha","nota_cierre":"Nota","rol":"Rol","profesor_id":"Profe","profe_antes":"Profe antes",
    "monto_turno":"Pago por turno","valor":"Ajustes","enviado":"Enviada","semana_id":"Semana","tema":"Tema","nota":"Nota","marca":"Marca",
    "entrada":"Entrada","salida":"Salida","tipo":"Movimiento","alumnos":"Alumnos","por_alumno":"Por alumno","contado":"Contado","saldo_antes":"Saldo según la app","para_caja":"Para la caja chica","grupo_pedido":"Grupo pedido"}';
  k text; k2 text; vo jsonb; vn jsonb; ch jsonb := '{}'::jsonb; campos text;
  quien text; mirol text; nom text; res text; al uuid; cl text; prev bigint; nomal text; g text; f text;
begin
  if uid is null then return null; end if;   -- cambios de la base o del sistema: no se anotan
  -- al unir un pedido de acceso con el alumno que ya estaba cargado, el pedido se borra: no se anota como "borró al alumno"
  if tg_table_name = 'alumnos' and tg_op = 'DELETE' and current_setting('vibe.unir', true) = '1' then return null; end if;
  -- reordenar los grupos en el horario (ordenar_grupos) es solo cómo se ven: no se anota
  if tg_table_name = 'grupos' and current_setting('vibe.orden', true) = '1' then return null; end if;
  select coalesce(nullif(p.nombre, ''), p.email), p.rol into quien, mirol from perfiles p where p.id = uid;
  r := coalesce(n, o);

  -- listas y notas: una fila por lista / examen y persona, se van sumando las marcas de ese rato
  if t in ('asistencia', 'notas') then
    k := case t when 'asistencia' then 'marca' else 'nota' end;
    vo := case when o is not null then o -> k end; vn := case when n is not null then n -> k end;
    if tg_op = 'UPDATE' and vo is not distinct from vn then return null; end if;
    al := (r ->> 'alumno_id')::uuid;
    nomal := coalesce((select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = al), al::text);
    cl := case t when 'asistencia' then (r ->> 'grupo_id') || '|' || (r ->> 'fecha') || '|' || coalesce(r ->> 'turno', 'Mañana') else r ->> 'examen_id' end;
    select a.id into prev from actividad a
      where a.tabla = t and a.clave = cl and a.user_id = uid and (a.accion = 'borrar') = (tg_op = 'DELETE')
        and coalesce(a.hasta, a.cuando) > now() - interval '20 minutes'
      order by a.id desc limit 1;
    if prev is null then
      insert into actividad (user_id, quien, rol, tabla, accion, clave, resumen, cambios, hasta)
      values (uid, quien, mirol, t, acc, cl, '…', jsonb_build_object(nomal, jsonb_build_array(vo, vn)), now()) returning id into prev;
    else
      update actividad a set hasta = now(),
        cambios = case when a.cambios ? nomal then jsonb_set(a.cambios, array[nomal], jsonb_build_array(a.cambios -> nomal -> 0, vn))
                       else a.cambios || jsonb_build_object(nomal, jsonb_build_array(vo, vn)) end
      where a.id = prev;
    end if;
    if t = 'asistencia' then
      g := (select nombre from grupos where id = (r ->> 'grupo_id')::uuid);
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Llamó lista de ' when 'editar' then 'Corrigió la lista de ' else 'Borró la lista de ' end)
        || coalesce(g, 'un grupo') || ' · ' || to_char((r ->> 'fecha')::date, 'DD/MM') || ' ' || lower(coalesce(r ->> 'turno', 'Mañana')) || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
        || coalesce(' (' || (select string_agg(c || ' ' || m, ' · ' order by array_position(array['P','T','A','J'], m))
                             from (select v -> 1 ->> 0 as m, count(*) as c from jsonb_each(a.cambios) e(kk, v) where v -> 1 ->> 0 is not null group by 1) s) || ')', '')
      where a.id = prev;
    else
      select e.nombre, gg.nombre into nom, g from examenes e left join grupos gg on gg.id = e.grupo_id where e.id = (r ->> 'examen_id')::uuid;
      update actividad a set resumen =
        (case a.accion when 'crear' then 'Cargó notas de ' when 'editar' then 'Corrigió notas de ' else 'Borró notas de ' end)
        || coalesce(nom, 'un examen') || coalesce(' (' || g || ')', '') || ': '
        || (select count(*) from jsonb_object_keys(a.cambios)) || ' alumno' || case when (select count(*) from jsonb_object_keys(a.cambios)) = 1 then '' else 's' end
      where a.id = prev;
    end if;
    return null;
  end if;

  -- la marca del turno de oficina sale de la entrada/salida, que ya queda anotada en "marcaciones": no se repite
  if t = 'oficina_turnos' and tg_op = 'UPDATE' and (o - 'marcado_en') = (n - 'marcado_en') then return null; end if;

  -- qué cambió
  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(n) loop
      continue when k = any(ign);
      vo := o -> k; vn := n -> k;
      continue when vo is not distinct from vn;
      if jsonb_typeof(vo) = 'object' and jsonb_typeof(vn) = 'object' then
        for k2 in select x from (select jsonb_object_keys(vo) x union select jsonb_object_keys(vn)) s loop
          if (vo -> k2) is distinct from (vn -> k2) then ch := ch || jsonb_build_object(k || '.' || k2, jsonb_build_array(vo -> k2, vn -> k2)); end if;
        end loop;
      else
        ch := ch || jsonb_build_object(k, jsonb_build_array(public.act_valor(k, vo), public.act_valor(k, vn)));
      end if;
    end loop;
    if ch = '{}'::jsonb then return null; end if;
  else
    for k in select jsonb_object_keys(r) loop
      continue when k = any(ign) or jsonb_typeof(r -> k) in ('null', 'object', 'array') or r ->> k = '';
      continue when jsonb_typeof(r -> k) = 'boolean' and r ->> k = 'false';
      continue when t = 'alumnos' and k in ('descuento', 'descuento_monto') and r ->> k = '0';
      ch := ch || jsonb_build_object(k, case when tg_op = 'INSERT' then jsonb_build_array(null, public.act_valor(k, r -> k))
                                             else jsonb_build_array(public.act_valor(k, r -> k), null) end);
    end loop;
  end if;
  select string_agg(coalesce(lbl ->> split_part(x, '.', 1), split_part(x, '.', 1))
                    || case when position('.' in x) > 0 and split_part(x, '.', 1) <> 'valor' then ' ' || split_part(x, '.', 2)
                            when split_part(x, '.', 1) = 'valor' then '' else '' end, ', ')
    into campos from (select distinct case when split_part(x0, '.', 1) = 'valor' then split_part(x0, '.', 2) when split_part(x0, '.', 1) = 'ajustes' then 'ajustes' else x0 end as x
                      from jsonb_object_keys(ch) x0) s;

  -- de quién / de qué se trata
  nom := case t
    when 'alumnos' then coalesce(nullif(btrim(coalesce(r ->> 'nombre', '') || ' ' || coalesce(r ->> 'apellido', '')), ''), r ->> 'email')
    when 'pagos' then (select nullif(btrim(nombre || ' ' || apellido), '') from alumnos where id = (r ->> 'alumno_id')::uuid)
    when 'grupos' then r ->> 'nombre'
    when 'examenes' then r ->> 'nombre'
    when 'links_inscripcion' then r ->> 'titulo'
    when 'tareas' then r ->> 'titulo'
    when 'caja_movs' then r ->> 'concepto'
    when 'perfiles' then coalesce(nullif(r ->> 'nombre', ''), r ->> 'email')
    when 'profesores' then r ->> 'nombre'
    when 'disponibilidad' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    when 'cambios' then (select nombre from profesores where id = (r ->> 'profesor_id')::uuid)
    else (select coalesce(nullif(nombre, ''), email) from perfiles where id = nullif(r ->> 'user_id', '')::uuid) end;
  nom := coalesce(nom, '—');
  al := case t when 'alumnos' then (r ->> 'id')::uuid when 'pagos' then (r ->> 'alumno_id')::uuid end;
  f := case when r ? 'fecha' then to_char((r ->> 'fecha')::date, 'DD/MM') end;
  g := case when r ? 'grupo_id' then (select nombre from grupos where id = nullif(r ->> 'grupo_id', '')::uuid) end;

  res := case t
    when 'alumnos' then case
      when acc = 'crear' then 'Alumno nuevo: ' || nom
      when acc = 'borrar' then 'Borró al alumno ' || nom
      when ch ? 'user_id' and o ->> 'user_id' is null and current_setting('vibe.unir', true) = '1' then
        'Unió la cuenta de ' || coalesce(n ->> 'email', 'la app') || ' a ' || nom || ' (ya estaba cargado)'
      when ch ? 'estado' and n ->> 'estado' = 'baja' then 'Dio de baja a ' || nom
      when ch ? 'estado' and o ->> 'estado' = 'baja' then 'Volvió a activar a ' || nom
      when ch ? 'grupo_id' and o ->> 'grupo_id' is null then 'Asignó a ' || nom || ' al grupo ' || coalesce(g, '—')
      when ch ? 'grupo_id' then 'Cambió de grupo a ' || nom || ': ' || coalesce(ch -> 'grupo_id' ->> 0, '—') || ' → ' || coalesce(g, '—')
      when (select bool_and(x like 'ajustes.%') from jsonb_object_keys(ch) x) then 'Ajustó las cuotas de ' || nom || coalesce(' (' || g || ')', '')
      else 'Editó a ' || nom || ' (' || campos || ')' end
    when 'pagos' then case acc
      when 'crear' then 'Cobró ' || act_gs((r ->> 'monto')::numeric) || ' a ' || nom || ' · ' || coalesce(r ->> 'concepto', '') || ' · ' || coalesce(r ->> 'metodo', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
        || case when coalesce((r ->> 'para_caja')::numeric, 0) > 0 then ' · ' || act_gs((r ->> 'para_caja')::numeric) || ' para la caja chica' else '' end
      when 'borrar' then 'Anuló el pago de ' || nom || ': ' || act_gs((r ->> 'monto')::numeric) || ' · ' || coalesce(r ->> 'concepto', '') || ' (recibo N° ' || coalesce(r ->> 'nro', '') || ')'
      else 'Editó el pago de ' || nom || ' (recibo N° ' || coalesce(r ->> 'nro', '') || '): ' || campos end
    when 'examenes' then case acc when 'crear' then 'Creó el examen ' || nom || coalesce(' (' || g || ')', '')
      when 'borrar' then 'Borró el examen ' || nom || coalesce(' (' || g || ')', '') else 'Editó el examen ' || nom || ': ' || campos end
    when 'grupos' then case acc when 'crear' then 'Creó el grupo ' || nom when 'borrar' then 'Borró el grupo ' || nom else 'Editó el grupo ' || nom || ': ' || campos end
    when 'links_inscripcion' then case acc when 'crear' then 'Creó el link de inscripción ' || nom when 'borrar' then 'Borró el link de inscripción ' || nom
      else 'Editó el link de inscripción ' || nom || ': ' || campos end
    when 'oficina_turnos' then case
      when acc = 'crear' and r ->> 'estado' = 'pendiente' and (r ->> 'user_id')::uuid = uid then 'Pidió el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'crear' then 'Asignó a ' || nom || ' el turno ' || lower(r ->> 'turno') || ' del ' || f
      when acc = 'borrar' then 'Quitó a ' || nom || ' del turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null and (r ->> 'user_id')::uuid = uid then 'Marcó su turno ' || lower(r ->> 'turno') || ' del ' || f
      when ch ? 'marcado_en' and n ->> 'marcado_en' is not null then 'Marcó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'asignado' then 'Aprobó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el turno ' || lower(r ->> 'turno') || ' de ' || nom || ' (' || f || ')'
      else 'Editó el turno de ' || nom || ' (' || f || '): ' || campos end
    when 'tareas' then case
      when acc = 'crear' then 'Anotó la tarea: ' || nom
      when acc = 'borrar' then 'Borró la tarea: ' || nom
      when ch ? 'hecha' and (n ->> 'hecha')::boolean then 'Hizo la tarea: ' || nom
      when ch ? 'hecha' then 'Volvió a abrir la tarea: ' || nom
      else 'Editó la tarea ' || nom || ' (' || campos || ')' end
    when 'cambios' then case
      when acc = 'crear' then 'Pidió cambio de clase: ' || coalesce(g, '') || ' · ' || coalesce(f, '') || ' ' || lower(coalesce(r ->> 'turno', ''))
      when acc = 'borrar' then 'Borró el pedido de cambio de ' || nom
      when ch ? 'estado' and n ->> 'estado' = 'aprobado' then 'Aprobó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      when ch ? 'estado' and n ->> 'estado' = 'rechazado' then 'Rechazó el cambio de ' || nom || ': ' || coalesce(g, '') || ' · ' || coalesce(f, '')
      else 'Editó el pedido de cambio de ' || nom || ': ' || campos end
    when 'perfiles' then case
      when acc = 'crear' then 'Creó la cuenta de ' || nom
      when acc = 'borrar' then 'Borró la cuenta de ' || nom
      when ch ? 'rol' then 'Cambió el rol de ' || nom || ': ' || coalesce(o ->> 'rol', '') || ' → ' || coalesce(n ->> 'rol', '')
      when ch ? 'activo' and not (n ->> 'activo')::boolean then 'Quitó el acceso a ' || nom
      when ch ? 'activo' then 'Devolvió el acceso a ' || nom
      else 'Editó la cuenta de ' || nom || ': ' || campos end
    when 'profesores' then case acc when 'crear' then 'Sumó al profe ' || nom || ' al plantel' when 'borrar' then 'Borró al profe ' || nom || ' del plantel'
      else 'Editó al profe ' || nom || ': ' || campos end
    when 'disponibilidad' then case
      when (select user_id from profesores where id = (r ->> 'profesor_id')::uuid) = uid then 'Cargó su disponibilidad (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'oficina_disp' then case
      when (r ->> 'user_id')::uuid = uid then 'Cargó su disponibilidad de oficina (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')'
      else 'Corrigió la disponibilidad de oficina de ' || nom || ' (' || coalesce(act_valor('semana_id', r -> 'semana_id') #>> '{}', '') || ')' end
    when 'marcaciones' then case
      when acc = 'borrar' then 'Borró las horas de ' || nom || ' del ' || f || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'corregido_en') is not null and (n ->> 'corregido_en') is distinct from (o ->> 'corregido_en') then
        (case when acc = 'crear' then 'Cargó ' else 'Corrigió ' end)
        || case when (r ->> 'user_id')::uuid = uid then 'sus horas' else 'las horas de ' || nom end
        || ' del ' || f || ' (' || lower(r ->> 'turno') || '): '
        || coalesce(nullif(concat_ws(', ', public.act_hora_cambio(o, n, 'entrada'), public.act_hora_cambio(o, n, 'salida')), ''), 'sin cambios de hora')
        || coalesce(' · “' || nullif(n ->> 'motivo', '') || '”', '')
      when (n ->> 'salida_marcada') is not null and (o ->> 'salida_marcada') is null then
        'Marcó su salida: ' || public.hora_py((n ->> 'salida')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      when (n ->> 'entrada_marcada') is not null and (o ->> 'entrada_marcada') is null then
        'Marcó su entrada: ' || public.hora_py((n ->> 'entrada')::timestamptz) || ' (' || lower(r ->> 'turno') || ')'
      else 'Editó las horas de ' || nom || ' (' || f || '): ' || coalesce(campos, '') end
    when 'caja_movs' then case
      when acc = 'crear' and r ->> 'pago_id' is not null then 'Apartó ' || act_gs((r ->> 'monto')::numeric) || ' para la caja chica: ' || nom
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' and r ->> 'categoria' = 'cuotas' then
        'Apartó ' || act_gs((r ->> 'monto')::numeric) || ' de las cuotas para la caja chica'
        || coalesce(' (' || (r ->> 'alumnos') || ' alumno' || case when r ->> 'alumnos' = '1' then '' else 's' end || ' × ' || act_gs((r ->> 'por_alumno')::numeric) || ')', '')
      when acc = 'crear' and r ->> 'tipo' = 'ingreso' then 'Entró a la caja chica ' || act_gs((r ->> 'monto')::numeric) || ': ' || nom
      when acc = 'crear' and r ->> 'tipo' = 'gasto' then 'Pagó ' || act_gs((r ->> 'monto')::numeric) || ' de la caja chica: ' || nom
      when acc = 'crear' then 'Contó la caja chica: había ' || act_gs((r ->> 'contado')::numeric)
        || case when (r ->> 'monto')::bigint = 0 then ' (coincide con la app)' when (r ->> 'monto')::bigint < 0 then ' (faltaban ' || act_gs(-(r ->> 'monto')::numeric) || ')'
                else ' (sobraban ' || act_gs((r ->> 'monto')::numeric) || ')' end
      when acc = 'borrar' and r ->> 'tipo' = 'arqueo' then 'Borró de la caja chica el arqueo del ' || f
      when acc = 'borrar' then 'Borró de la caja chica: ' || act_gs((r ->> 'monto')::numeric) || ' · ' || nom || ' (' || f || ')'
      else 'Editó un movimiento de la caja chica (' || nom || '): ' || coalesce(campos, '') end
    when 'oficina_montos' then 'Cambió el pago por turno de ' || nom
    when 'config' then 'Cambió los ajustes: ' || coalesce(campos, '')
    else initcap(acc) || ' en ' || t end;

  insert into actividad (user_id, quien, rol, tabla, accion, clave, alumno_id, resumen, cambios)
  values (uid, quien, mirol, t, acc, coalesce(r ->> 'id', r ->> 'clave', r ->> 'user_id'), al, coalesce(res, initcap(acc) || ' en ' || t), ch);
  return null;
exception when others then
  -- el registro nunca debe trabar el trabajo de nadie
  raise warning 'actividad_anotar(%): %', t, sqlerrm;
  return null;
end $$;

-- ============================================================
-- clases-perdidas.sql
-- ============================================================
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

-- ============================================================
-- feriados-grupo.sql
-- ============================================================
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

-- ============================================================
-- clase-notas.sql
-- ============================================================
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

-- ============================================================
-- disp-nota.sql
-- ============================================================
-- VIBE · "esta semana no puedo" y observación en la disponibilidad (13/12/2026)
-- Pedido de Guido: que el profe avise en la app que esa semana no puede dar clases (para distinguirlo de quien se olvidó
-- de cargar) y que pueda dejar una observación opcional (por qué no puede, o algo sobre sus turnos).
-- "No puede" = disponibilidad enviada sin ningún turno marcado (no hace falta otra columna); la observación va en `nota`.
-- Los permisos de la tabla no cambian: cada profe ve y edita la suya mientras la carga está abierta; la dirección, todas.

alter table public.disponibilidad add column if not exists nota text;
alter table public.disponibilidad drop constraint if exists disponibilidad_nota_ok;
alter table public.disponibilidad add constraint disponibilidad_nota_ok check (nota is null or length(nota) <= 500);

-- ============================================================
-- clave-anular.sql
-- ============================================================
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

-- ============================================================
-- clave-primeras.sql
-- ============================================================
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
