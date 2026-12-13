-- VIBE · "esta semana no puedo" y observación en la disponibilidad (13/12/2026)
-- Pedido de Guido: que el profe avise en la app que esa semana no puede dar clases (para distinguirlo de quien se olvidó
-- de cargar) y que pueda dejar una observación opcional (por qué no puede, o algo sobre sus turnos).
-- "No puede" = disponibilidad enviada sin ningún turno marcado (no hace falta otra columna); la observación va en `nota`.
-- Los permisos de la tabla no cambian: cada profe ve y edita la suya mientras la carga está abierta; la dirección, todas.

alter table public.disponibilidad add column if not exists nota text;
alter table public.disponibilidad drop constraint if exists disponibilidad_nota_ok;
alter table public.disponibilidad add constraint disponibilidad_nota_ok check (nota is null or length(nota) <= 500);
