-- =====================================================================
-- App.Mi.Salud — esquema completo en Supabase propio
-- Cuenta: la de Juan exclusiva para esta app. Dos proyectos: TEST y PROD.
-- Correr primero en TEST y, cuando esté validado, en PROD.
-- Regla: siempre escribir el esquema delante de la tabla (salud.xxx).
-- Se puede correr más de una vez: no borra datos.
-- =====================================================================

create schema if not exists salud;
grant usage on schema salud to authenticated, service_role;

-- ---------------------------------------------------------------------
-- Perfil: una sola fila por usuario.
-- La edad se calcula desde la fecha de nacimiento; el peso va aparte, con fecha.
-- ---------------------------------------------------------------------
create table if not exists salud.perfil (
  user_id           uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  nombre            text,
  fecha_nacimiento  date,
  sexo              text check (sexo in ('masculino','femenino')),
  altura_cm         numeric(5,1) check (altura_cm between 100 and 250),
  objetivo          text,                        -- ej.: bajar de peso
  peso_objetivo_kg  numeric(5,1),
  dias_gym          smallint default 3 check (dias_gym between 0 and 7),
  hora_bici         time,                        -- bici fija a la mañana
  actualizado_en    timestamptz not null default now()
);

-- Peso con fecha, para ver la evolución. Uno por día.
create table if not exists salud.pesos (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  fecha      date not null,
  peso_kg    numeric(5,1) not null check (peso_kg between 30 and 300),
  nota       text,
  creado_en  timestamptz not null default now(),
  unique (user_id, fecha)
);

-- ---------------------------------------------------------------------
-- Nutrición
-- ---------------------------------------------------------------------
-- Una fila por comida registrada. La foto va en Storage (bucket salud-fotos).
-- La estimación (kcal, macros, descripción, evaluación contra el plan) queda para siempre;
-- las fotos no se borran solas (decisión del 23/12/2026). Puede no tener foto y tener solo la nota.
create table if not exists salud.comidas (
  id               uuid primary key default gen_random_uuid(),
  user_id          uuid not null default auth.uid() references auth.users(id) on delete cascade,
  fecha            date not null,
  hora             time not null,
  tipo             text not null check (tipo in ('desayuno','almuerzo','merienda','cena','colacion')),
  nota             text,
  foto_path        text,
  foto_borrada_en  timestamptz,
  kcal             numeric(7,1),
  proteinas_g      numeric(6,1),
  carbohidratos_g  numeric(6,1),
  grasas_g         numeric(6,1),
  descripcion      text,
  evaluacion       text check (evaluacion in ('bien','regular','mal')),  -- contra el plan de la nutricionista
  comentario       text,                                                 -- qué faltó o sobró del plato
  analizada_en     timestamptz,
  creado_en        timestamptz not null default now(),
  actualizado_en   timestamptz not null default now()
);
create index if not exists comidas_user_fecha_idx on salud.comidas (user_id, fecha);
-- Porciones por grupo que tenía la comida (las carga Claude al analizar la foto),
-- ej.: {"vegetales":0.5,"proteinas":1,"almidones":2}. Se comparan con la meta diaria de cada grupo.
alter table salud.comidas add column if not exists porciones jsonb;
-- Hasta 3 fotos por comida, cada una con su dato: [{"path":"...","nota":"..."}]. foto_path guarda la primera y nota todo el texto junto.
alter table salud.comidas add column if not exists fotos jsonb check (jsonb_typeof(fotos) = 'array' and jsonb_array_length(fotos) between 1 and 3);
-- Almuerzo y cena son obligatorios: si no hay comida cargada, la fila lleva estado
-- (sin_registro = comió y no lo anotó, no_comi = no comió). Vacío = comida normal.
alter table salud.comidas add column if not exists estado text check (estado in ('sin_registro','no_comi'));
create unique index if not exists comidas_estado_uno_idx on salud.comidas (user_id, fecha, tipo) where estado is not null;

-- Agua: vasos de 250 ml por día (2 L = 8 vasos).
create table if not exists salud.agua (
  user_id  uuid not null default auth.uid() references auth.users(id) on delete cascade,
  fecha    date not null,
  vasos    smallint not null default 0 check (vasos between 0 and 30),
  primary key (user_id, fecha)
);

-- Grupos de alimentos del plan de la nutricionista (vegetales, proteínas, etc.)
-- con su regla de porciones y el sector del súper donde se compran.
-- Los datos del plan se cargan aparte (Mis datos), nunca van al repo.
create table if not exists salud.grupos (
  user_id  uuid not null default auth.uid() references auth.users(id) on delete cascade,
  id       text not null,                       -- ej.: vegetales
  nombre   text not null,
  regla    text,                                -- porciones según el plan
  sector   text not null,                       -- verduleria, carniceria, almacen, lacteos
  orden    smallint not null default 0,
  primary key (user_id, id)
);
-- Meta diaria de porciones del grupo (de min a max; max vacío = sin tope).
-- meta_nota: aclaración, ej. "a confirmar con Valeria".
alter table salud.grupos add column if not exists meta_min numeric(4,1);
alter table salud.grupos add column if not exists meta_max numeric(4,1);
alter table salud.grupos add column if not exists meta_nota text;

-- Mis alimentos: catálogo del plan + qué le gusta a Juan y qué tiene en casa.
-- en_casa lo marca la lista de Súper al comprar y lo usa "Preparate algo".
create table if not exists salud.alimentos (
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  alimento   text not null,                    -- id corto, ej.: pollo
  le_gusta   boolean not null default false,
  en_casa    boolean not null default false,
  primary key (user_id, alimento)
);
alter table salud.alimentos add column if not exists nombre text;
alter table salud.alimentos add column if not exists grupo text;
alter table salud.alimentos add column if not exists orden smallint not null default 0;
-- comprar: marcado en Mis alimentos, arma la lista de Súper (independiente de le_gusta).
-- propio: alimento agregado por Juan desde la app (se puede borrar; los del plan no).
alter table salud.alimentos add column if not exists comprar boolean not null default false;
alter table salud.alimentos add column if not exists propio boolean not null default false;
-- porcion: tamaño de 1 porción (lo carga Claude al analizar), ej.: 1 rodaja fina, unos 40 g.
alter table salud.alimentos add column if not exists porcion text;

-- Ideas de comidas del plan. momento: desayuno (sirve también de merienda),
-- almuerzo (sirve también de cena) o colacion.
-- ingredientes: ids de alimentos; 'g:<grupo>' = cualquier alimento de ese grupo.
create table if not exists salud.ideas (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null default auth.uid() references auth.users(id) on delete cascade,
  momento      text not null check (momento in ('desayuno','almuerzo','colacion')),
  texto        text not null,
  ingredientes text[] not null default '{}',
  orden        smallint not null default 0
);

-- Ideas del día tildadas como comidas (checkbox de "Ideas para hoy").
create table if not exists salud.plan_dia (
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  fecha      date not null,
  tipo       text not null check (tipo in ('desayuno','almuerzo','merienda','cena','colacion')),
  idea       text not null,
  hecha      boolean not null default false,
  primary key (user_id, fecha, tipo)
);

-- ---------------------------------------------------------------------
-- Gym y bici
-- ---------------------------------------------------------------------
-- Una fila por sesión: gym (rutina de 3 días), bici fija o caminata. Las cargadas a mano desde el calendario no tienen rutina_dia.
create table if not exists salud.sesiones (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  fecha         date not null,
  tipo          text not null check (tipo in ('gym','bici','caminata','hiit','stret')),
  rutina_dia    text,                          -- ej.: 'A', 'B', 'C' (solo gym)
  duracion_min  smallint check (duracion_min between 0 and 600),
  sensacion     text check (sensacion in ('facil','justo','dificil')),  -- ajusta la sesión siguiente
  nota          text,
  terminada     boolean not null default false,
  creado_en     timestamptz not null default now()
);
create index if not exists sesiones_user_fecha_idx on salud.sesiones (user_id, fecha);
-- Bases ya creadas: suma 'caminata', 'hiit' y 'stret' al tipo.
alter table salud.sesiones drop constraint if exists sesiones_tipo_check;
alter table salud.sesiones add constraint sesiones_tipo_check check (tipo in ('gym','bici','caminata','hiit','stret'));
-- Actividad programada a futuro desde el calendario (terminada = false hasta que se marca hecha).
alter table salud.sesiones add column if not exists planificada boolean not null default false;

-- Cada serie hecha: base de la progresión automática (8 a 12 reps; si completa todo, sube peso).
create table if not exists salud.series (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  sesion_id   uuid not null references salud.sesiones(id) on delete cascade,
  ejercicio   text not null,                   -- id del ejercicio en el catálogo de la app
  serie       smallint not null check (serie between 1 and 10),
  reps        smallint check (reps between 0 and 100),
  peso_kg     numeric(5,1) check (peso_kg between 0 and 500),
  creado_en   timestamptz not null default now()
);
create index if not exists series_user_ejercicio_idx on salud.series (user_id, ejercicio, creado_en);

-- ---------------------------------------------------------------------
-- Analíticas: una fila por estudio y una por cada valor medido.
-- ---------------------------------------------------------------------
create table if not exists salud.analiticas (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null default auth.uid() references auth.users(id) on delete cascade,
  fecha        date not null,
  laboratorio  text,
  nota         text,
  creado_en    timestamptz not null default now(),
  unique (user_id, fecha)
);

create table if not exists salud.analitica_valores (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  analitica_id  uuid not null references salud.analiticas(id) on delete cascade,
  seccion       text,                          -- ej.: Lípidos, Tiroides, Hemograma
  indicador     text not null,                 -- ej.: Colesterol LDL
  valor         numeric(10,3),
  valor_texto   text,                          -- para resultados no numéricos (ej.: Negativo)
  unidad        text,
  rango_texto   text,                          -- tal como lo informa el laboratorio
  estado        text check (estado in ('ok','limite','fuera')),
  orden         smallint,
  unique (analitica_id, indicador)
);

-- Medidas del cuerpo (23/12/2026): cintura y cuello con cada peso, muñeca una sola vez en el perfil.
alter table salud.pesos add column if not exists cintura_cm numeric(5,1) check (cintura_cm between 40 and 250), add column if not exists cuello_cm numeric(4,1) check (cuello_cm between 20 and 80);
alter table salud.perfil add column if not exists muneca_cm numeric(4,1) check (muneca_cm between 10 and 30);
-- Meta de calorías por día (28/12/2026): da el color del día en el calendario de Resumen.
alter table salud.perfil add column if not exists kcal_min int, add column if not exists kcal_max int;

-- ---------------------------------------------------------------------
-- Seguridad: cada tabla con RLS y cada usuario solo ve y escribe sus filas.
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['perfil','pesos','comidas','agua','grupos','alimentos','ideas','plan_dia','sesiones','series','analiticas','analitica_valores'] loop
    execute format('alter table salud.%I enable row level security', t);
    execute format('drop policy if exists %I on salud.%I', t || '_propias', t);
    execute format('create policy %I on salud.%I for all to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()))', t || '_propias', t);
    execute format('grant select, insert, update, delete on salud.%I to authenticated', t);
    execute format('grant all on salud.%I to service_role', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- Respaldo de comidas (28/12/2026): cada alta, cambio o borrado deja una copia de la fila en comidas_historial.
-- Alta y cambio guardan cómo quedó; borrado, cómo estaba. La app no la ve y las copias no se cambian ni se borran.
-- Ver versiones:  select id, guardado_en, accion, datos from salud.comidas_historial where comida_id = '...' order by id;
-- Recuperar una:  select salud.restaurar_comida(ID_DE_LA_VERSION);   (las fotos borradas de Storage no vuelven)
-- ---------------------------------------------------------------------
create table if not exists salud.comidas_historial (
  id           bigint generated always as identity primary key,
  comida_id    uuid not null,
  accion       text not null check (accion in ('inicial','alta','cambio','borrado')),
  datos        jsonb not null,
  guardado_en  timestamptz not null default now()
);
create index if not exists comidas_historial_comida_idx on salud.comidas_historial (comida_id, id);
alter table salud.comidas_historial enable row level security;
revoke all on salud.comidas_historial from public, anon, authenticated;

create or replace function salud.guardar_historial_comida() returns trigger
  language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    insert into salud.comidas_historial (comida_id, accion, datos) values (old.id, 'borrado', to_jsonb(old));
  elsif tg_op = 'INSERT' then
    insert into salud.comidas_historial (comida_id, accion, datos) values (new.id, 'alta', to_jsonb(new));
  elsif new is distinct from old then
    insert into salud.comidas_historial (comida_id, accion, datos) values (new.id, 'cambio', to_jsonb(new));
  end if;
  return null;
end $$;
drop trigger if exists comidas_historial_trg on salud.comidas;
create trigger comidas_historial_trg after insert or update or delete on salud.comidas
  for each row execute function salud.guardar_historial_comida();

create or replace function salud.proteger_historial() returns trigger
  language plpgsql set search_path = '' as $$
begin raise exception 'El historial de comidas no se cambia ni se borra'; end $$;
drop trigger if exists comidas_historial_fijo_trg on salud.comidas_historial;
create trigger comidas_historial_fijo_trg before update or delete or truncate on salud.comidas_historial
  for each statement execute function salud.proteger_historial();

create or replace function salud.restaurar_comida(version bigint) returns uuid
  language plpgsql set search_path = '' as $$
declare h salud.comidas_historial;
begin
  select * into h from salud.comidas_historial where id = version;
  if not found then raise exception 'No existe la versión %', version; end if;
  delete from salud.comidas where id = h.comida_id;
  insert into salud.comidas select (jsonb_populate_record(null::salud.comidas, h.datos)).*;
  return h.comida_id;
end $$;
revoke execute on function salud.guardar_historial_comida(), salud.proteger_historial(), salud.restaurar_comida(bigint) from public, anon, authenticated;

-- Copia inicial de lo que ya había (solo las comidas que todavía no tienen ninguna versión).
insert into salud.comidas_historial (comida_id, accion, datos)
select c.id, 'inicial', to_jsonb(c) from salud.comidas c
where not exists (select 1 from salud.comidas_historial h where h.comida_id = c.id);

-- ---------------------------------------------------------------------
-- Ping: lo llama un GitHub Action cada 2 días para que el proyecto gratuito
-- no se pause por falta de uso. Solo devuelve la hora, no lee ningún dato.
-- ---------------------------------------------------------------------
create or replace function salud.ping() returns timestamptz
  language sql stable as $$ select now() $$;
grant usage on schema salud to anon;
grant execute on function salud.ping() to anon;

-- ---------------------------------------------------------------------
-- Storage: bucket privado para las fotos de comidas (máx. 1 MB, solo JPEG).
-- Cada usuario solo ve y escribe en su carpeta: <user_id>/<fecha>/<archivo>.jpg
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('salud-fotos', 'salud-fotos', false, 1048576, array['image/jpeg'])
on conflict (id) do nothing;

drop policy if exists "salud_fotos_propias" on storage.objects;
create policy "salud_fotos_propias" on storage.objects
  for all to authenticated
  using (bucket_id = 'salud-fotos' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'salud-fotos' and (storage.foldername(name))[1] = (select auth.uid())::text);

-- ---------------------------------------------------------------------
-- PASOS MANUALES después de correr este SQL (una vez por proyecto):
-- 1. Project Settings → Data API → Exposed schemas → agregar `salud` → Save.
-- 2. Authentication → Users → Add user → crear el usuario de Juan (mail y contraseña).
-- 3. Authentication → Sign In / Providers → desactivar "Allow new users to sign up"
--    (la app es de uso personal: nadie más puede registrarse).
-- 4. Project Settings → API: copiar Project URL y la clave anon/publishable
--    para pegarlas en index.html.
-- ---------------------------------------------------------------------
