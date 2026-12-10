-- BLUES / VFL Kalender: esquema da base de dados (Supabase / Postgres)
-- Correr uma vez no SQL Editor do Supabase.

-- ===== Locais =====
create table if not exists locations (
  id text primary key,            -- 'BLUES' ou 'VFL'
  name text not null
);
insert into locations (id, name) values ('BLUES', 'BLUES'), ('VFL', 'VFL')
  on conflict (id) do nothing;

-- ===== Pessoas (ligadas à autenticação do Supabase) =====
create table if not exists profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null,
  role text not null default 'worker' check (role in ('admin', 'worker')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Cria o perfil automaticamente quando alguém se regista
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, name)
  values (new.id, coalesce(new.raw_user_meta_data->>'name', new.email));
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and role = 'admin');
$$;

-- ===== Versammlungen (período em que se recolhe a disponibilidade) =====
create table if not exists rounds (
  id uuid primary key default gen_random_uuid(),
  title text not null,                       -- ex.: 'Versammlung Janeiro'
  from_date date not null,
  to_date date not null,
  meeting_date date,
  created_by uuid references profiles(id),
  created_at timestamptz not null default now()
);

-- ===== Disponibilidade (os "Termine" de cada pessoa) =====
create table if not exists availability (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references profiles(id) on delete cascade,
  day date not null,
  status text not null check (status in ('available', 'unavailable')),
  note text,
  updated_at timestamptz not null default now(),
  unique (profile_id, day)
);

-- ===== Turnos =====
create table if not exists shifts (
  id uuid primary key default gen_random_uuid(),
  location_id text not null references locations(id),
  day date not null,
  start_time time not null,
  end_time time not null,
  needed integer not null check (needed > 0),   -- quantas pessoas
  cancelled boolean not null default false,
  created_by uuid references profiles(id),
  created_at timestamptz not null default now()
);

-- ===== Quem está a trabalhar em cada turno =====
create table if not exists shift_assignments (
  shift_id uuid not null references shifts(id) on delete cascade,
  profile_id uuid not null references profiles(id) on delete cascade,
  status text not null default 'assigned' check (status in ('assigned', 'cancelled')),
  created_at timestamptz not null default now(),
  primary key (shift_id, profile_id)
);

-- Vista para o admin: quem trabalha em cada dia, por local
create or replace view day_roster as
select
  s.day,
  s.location_id,
  s.id as shift_id,
  s.start_time,
  s.end_time,
  s.needed,
  p.id as profile_id,
  p.name as worker_name
from shifts s
join shift_assignments a on a.shift_id = s.id and a.status = 'assigned'
join profiles p on p.id = a.profile_id
where s.cancelled = false
order by s.day, s.location_id, s.start_time, p.name;

-- ===== Notificações =====
create table if not exists notifications (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references profiles(id) on delete cascade,
  title text not null,
  body text,
  read_at timestamptz,
  created_at timestamptz not null default now()
);

-- ===== Segurança (RLS): quem pode ver e mudar o quê =====
alter table profiles enable row level security;
alter table rounds enable row level security;
alter table availability enable row level security;
alter table shifts enable row level security;
alter table shift_assignments enable row level security;
alter table notifications enable row level security;
alter table locations enable row level security;

-- Locais: todos os autenticados leem
create policy "locations read" on locations for select to authenticated using (true);

-- Pessoas: todos leem os nomes; cada um atualiza o próprio; admin atualiza qualquer um
create policy "profiles read" on profiles for select to authenticated using (true);
create policy "profiles update own" on profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid() and role = (select role from profiles where id = auth.uid()));
create policy "profiles admin update" on profiles for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- Versammlungen: todos leem; só admin cria/altera
create policy "rounds read" on rounds for select to authenticated using (true);
create policy "rounds admin write" on rounds for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- Disponibilidade: cada um gere a sua; admin vê tudo
create policy "availability own" on availability for all to authenticated
  using (profile_id = auth.uid()) with check (profile_id = auth.uid());
create policy "availability admin read" on availability for select to authenticated
  using (public.is_admin());

-- Turnos e atribuições: todos leem (cada um vê a sua escala); só admin escreve
create policy "shifts read" on shifts for select to authenticated using (true);
create policy "shifts admin write" on shifts for all to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy "assignments read" on shift_assignments for select to authenticated using (true);
create policy "assignments admin write" on shift_assignments for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- Notificações: cada um lê as suas; admin cria para qualquer pessoa
create policy "notifications own read" on notifications for select to authenticated
  using (profile_id = auth.uid());
create policy "notifications own update" on notifications for update to authenticated
  using (profile_id = auth.uid()) with check (profile_id = auth.uid());
create policy "notifications admin insert" on notifications for insert to authenticated
  with check (public.is_admin());

-- A vista day_roster herda as regras das tabelas base (shifts/shift_assignments/profiles).

-- ===== Horas registadas por cada pessoa (BLUES ou VFL) =====
create table if not exists public.work_logs (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles(id) on delete cascade,
  day date not null,
  location_id text not null references public.locations(id),
  start_time time not null,
  end_time time not null,
  created_at timestamptz not null default now(),
  unique (profile_id, day)
);
alter table public.work_logs enable row level security;
create policy "work_logs read" on public.work_logs for select to authenticated using (true);
create policy "work_logs own insert" on public.work_logs for insert to authenticated
  with check (profile_id = auth.uid());
create policy "work_logs own update" on public.work_logs for update to authenticated
  using (profile_id = auth.uid()) with check (profile_id = auth.uid());
create policy "work_logs own delete" on public.work_logs for delete to authenticated
  using (profile_id = auth.uid());
