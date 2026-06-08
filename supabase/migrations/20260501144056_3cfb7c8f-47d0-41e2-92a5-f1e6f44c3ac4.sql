-- Extensions
create extension if not exists vector;
create extension if not exists pg_trgm;

-- Roles
create type public.app_role as enum ('admin', 'user');

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  display_name text,
  created_at timestamptz not null default now()
);

create table public.user_roles (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  role public.app_role not null,
  created_at timestamptz not null default now(),
  unique (user_id, role)
);

create or replace function public.has_role(_user_id uuid, _role public.app_role)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.user_roles where user_id = _user_id and role = _role)
$$;

-- Auto-create profile + assign first user as admin
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  user_count int;
begin
  insert into public.profiles (id, email, display_name)
  values (new.id, new.email, coalesce(new.raw_user_meta_data->>'display_name', split_part(new.email, '@', 1)));

  select count(*) into user_count from public.user_roles;
  if user_count = 0 then
    insert into public.user_roles (user_id, role) values (new.id, 'admin');
  else
    insert into public.user_roles (user_id, role) values (new.id, 'user');
  end if;

  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- updated_at helper
create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$
begin new.updated_at = now(); return new; end; $$;

-- Categories
create type public.autonomy_mode as enum ('auto_publish', 'draft_only', 'off');

create table public.categories (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  name text not null,
  description text,
  color text not null default '#7c3aed',
  gradient_from text not null default '#7c3aed',
  gradient_to text not null default '#06b6d4',
  icon text not null default 'sparkles',
  autonomy_mode public.autonomy_mode not null default 'draft_only',
  schedule_cron text not null default '0 */4 * * *',
  quality_threshold int not null default 70,
  max_per_run int not null default 3,
  dedup_window_hours int not null default 48,
  enabled boolean not null default true,
  sort_order int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger trg_categories_touch before update on public.categories
  for each row execute function public.touch_updated_at();

-- Sources
create type public.source_type as enum ('rss', 'web');

create table public.sources (
  id uuid primary key default gen_random_uuid(),
  category_id uuid references public.categories(id) on delete set null,
  name text not null,
  url text not null unique,
  type public.source_type not null default 'rss',
  enabled boolean not null default true,
  last_ok_at timestamptz,
  last_error text,
  error_count int not null default 0,
  trust_score int not null default 50,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger trg_sources_touch before update on public.sources
  for each row execute function public.touch_updated_at();

-- Keywords
create table public.keywords (
  id uuid primary key default gen_random_uuid(),
  category_id uuid references public.categories(id) on delete cascade,
  term text not null,
  score numeric not null default 0,
  trend_direction text,
  related jsonb default '[]'::jsonb,
  captured_at timestamptz not null default now()
);
create index on public.keywords (category_id, captured_at desc);

-- Storylines
create table public.storylines (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  entity text,
  summary text,
  started_at timestamptz not null default now(),
  last_event_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

-- Posts
create type public.post_status as enum ('draft', 'published', 'rejected', 'archived');

create table public.posts (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  title text not null,
  subtitle text,
  body_md text not null default '',
  hero_url text,
  hero_prompt text,
  summary text,
  takeaways jsonb default '[]'::jsonb,
  category_id uuid references public.categories(id) on delete set null,
  storyline_id uuid references public.storylines(id) on delete set null,
  status public.post_status not null default 'draft',
  quality_score int not null default 0,
  source_url text,
  source_name text,
  reasoning text,
  published_at timestamptz,
  embedding vector(768),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger trg_posts_touch before update on public.posts
  for each row execute function public.touch_updated_at();
create index posts_published_idx on public.posts (status, published_at desc);
create index posts_category_idx on public.posts (category_id, published_at desc);
create index posts_embedding_idx on public.posts using ivfflat (embedding vector_cosine_ops) with (lists = 100);

create table public.post_chunks (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts(id) on delete cascade,
  idx int not null,
  content text not null,
  embedding vector(768),
  created_at timestamptz not null default now()
);
create index post_chunks_embedding_idx on public.post_chunks using ivfflat (embedding vector_cosine_ops) with (lists = 100);
create index post_chunks_post_idx on public.post_chunks (post_id, idx);

create table public.storyline_events (
  id uuid primary key default gen_random_uuid(),
  storyline_id uuid not null references public.storylines(id) on delete cascade,
  post_id uuid not null references public.posts(id) on delete cascade,
  occurred_at timestamptz not null default now(),
  unique (storyline_id, post_id)
);

-- Candidates (URLs discovered, awaiting scraping)
create type public.candidate_status as enum ('discovered', 'scraped', 'rejected', 'duplicate', 'published');

create table public.candidates (
  id uuid primary key default gen_random_uuid(),
  url text not null unique,
  title text,
  source_id uuid references public.sources(id) on delete set null,
  keyword_id uuid references public.keywords(id) on delete set null,
  category_id uuid references public.categories(id) on delete set null,
  raw_text text,
  raw_html text,
  hero_url text,
  status public.candidate_status not null default 'discovered',
  reason text,
  discovered_at timestamptz not null default now()
);
create index candidates_status_idx on public.candidates (status, discovered_at desc);

-- Agent runs / tool calls
create type public.agent_kind as enum ('orchestrator','keyword','discovery','scraper','curator','editor','publisher');
create type public.run_status as enum ('running','succeeded','failed','cancelled');

create table public.agent_runs (
  id uuid primary key default gen_random_uuid(),
  agent public.agent_kind not null,
  parent_run_id uuid references public.agent_runs(id) on delete set null,
  category_id uuid references public.categories(id) on delete set null,
  status public.run_status not null default 'running',
  input jsonb,
  output jsonb,
  error text,
  tokens_in int default 0,
  tokens_out int default 0,
  started_at timestamptz not null default now(),
  finished_at timestamptz
);
create index agent_runs_started_idx on public.agent_runs (started_at desc);

create table public.tool_calls (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references public.agent_runs(id) on delete cascade,
  tool text not null,
  args jsonb,
  result jsonb,
  error text,
  latency_ms int,
  created_at timestamptz not null default now()
);
create index tool_calls_run_idx on public.tool_calls (run_id, created_at);

-- Analytics
create table public.visits (
  post_id uuid not null references public.posts(id) on delete cascade,
  day date not null,
  count int not null default 0,
  primary key (post_id, day)
);

create table public.rag_questions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete set null,
  post_id uuid references public.posts(id) on delete set null,
  question text not null,
  answer text,
  citations jsonb default '[]'::jsonb,
  created_at timestamptz not null default now()
);

-- Settings
create table public.settings (
  key text primary key,
  value jsonb not null,
  updated_at timestamptz not null default now()
);
create trigger trg_settings_touch before update on public.settings
  for each row execute function public.touch_updated_at();

-- Default settings
insert into public.settings (key, value) values
  ('llm', jsonb_build_object(
    'baseUrl','http://localhost:11434/v1',
    'model','qwen2.5:7b',
    'embeddingModel','nomic-embed-text',
    'apiKey','ollama'
  )),
  ('agents_enabled', to_jsonb(true));

-- Default categories
insert into public.categories (slug,name,description,color,gradient_from,gradient_to,icon,sort_order) values
  ('ai','Artificial Intelligence','Models, research, products, policy.','#8b5cf6','#7c3aed','#06b6d4','cpu',1),
  ('climate','Climate & Energy','Earth systems, energy transition, policy.','#10b981','#065f46','#fbbf24','leaf',2),
  ('markets','Markets','Equities, macro, crypto, deals.','#f59e0b','#0f172a','#f59e0b','trending-up',3),
  ('geopolitics','Geopolitics','States, conflict, diplomacy, trade.','#ef4444','#7f1d1d','#fb923c','globe',4),
  ('science','Science','Physics, biology, space, longevity.','#06b6d4','#0e7490','#a78bfa','flask-conical',5),
  ('culture','Culture','Film, music, internet, ideas.','#ec4899','#be185d','#fde047','sparkles',6);

-- RLS
alter table public.profiles enable row level security;
alter table public.user_roles enable row level security;
alter table public.categories enable row level security;
alter table public.sources enable row level security;
alter table public.keywords enable row level security;
alter table public.candidates enable row level security;
alter table public.posts enable row level security;
alter table public.post_chunks enable row level security;
alter table public.storylines enable row level security;
alter table public.storyline_events enable row level security;
alter table public.agent_runs enable row level security;
alter table public.tool_calls enable row level security;
alter table public.visits enable row level security;
alter table public.rag_questions enable row level security;
alter table public.settings enable row level security;

-- Profiles
create policy "profiles self read" on public.profiles for select using (auth.uid() = id or public.has_role(auth.uid(), 'admin'));
create policy "profiles self update" on public.profiles for update using (auth.uid() = id);

-- User roles
create policy "roles admin read" on public.user_roles for select using (public.has_role(auth.uid(), 'admin'));
create policy "roles self read" on public.user_roles for select using (auth.uid() = user_id);
create policy "roles admin write" on public.user_roles for all using (public.has_role(auth.uid(), 'admin')) with check (public.has_role(auth.uid(), 'admin'));

-- Public read tables
create policy "categories public read" on public.categories for select using (true);
create policy "categories admin write" on public.categories for all using (public.has_role(auth.uid(), 'admin')) with check (public.has_role(auth.uid(), 'admin'));

create policy "sources public read" on public.sources for select using (true);
create policy "sources admin write" on public.sources for all using (public.has_role(auth.uid(), 'admin')) with check (public.has_role(auth.uid(), 'admin'));

create policy "storylines public read" on public.storylines for select using (true);
create policy "storylines admin write" on public.storylines for all using (public.has_role(auth.uid(), 'admin')) with check (public.has_role(auth.uid(), 'admin'));

create policy "storyline_events public read" on public.storyline_events for select using (true);
create policy "storyline_events admin write" on public.storyline_events for all using (public.has_role(auth.uid(), 'admin')) with check (public.has_role(auth.uid(), 'admin'));

create policy "posts public read published" on public.posts for select using (status = 'published' or public.has_role(auth.uid(), 'admin'));
create policy "posts admin write" on public.posts for all using (public.has_role(auth.uid(), 'admin')) with check (public.has_role(auth.uid(), 'admin'));

create policy "post_chunks public read" on public.post_chunks for select using (
  exists (select 1 from public.posts p where p.id = post_id and (p.status = 'published' or public.has_role(auth.uid(),'admin')))
);
create policy "post_chunks admin write" on public.post_chunks for all using (public.has_role(auth.uid(), 'admin')) with check (public.has_role(auth.uid(), 'admin'));

-- Admin-only tables
create policy "keywords admin all" on public.keywords for all using (public.has_role(auth.uid(),'admin')) with check (public.has_role(auth.uid(),'admin'));
create policy "candidates admin all" on public.candidates for all using (public.has_role(auth.uid(),'admin')) with check (public.has_role(auth.uid(),'admin'));
create policy "agent_runs admin all" on public.agent_runs for all using (public.has_role(auth.uid(),'admin')) with check (public.has_role(auth.uid(),'admin'));
create policy "tool_calls admin all" on public.tool_calls for all using (public.has_role(auth.uid(),'admin')) with check (public.has_role(auth.uid(),'admin'));
create policy "settings admin all" on public.settings for all using (public.has_role(auth.uid(),'admin')) with check (public.has_role(auth.uid(),'admin'));
create policy "settings public read llm" on public.settings for select using (key in ('llm','agents_enabled'));

-- Visits
create policy "visits public read" on public.visits for select using (true);
create policy "visits admin write" on public.visits for all using (public.has_role(auth.uid(),'admin')) with check (public.has_role(auth.uid(),'admin'));

-- RAG questions
create policy "rag self read" on public.rag_questions for select using (auth.uid() = user_id or public.has_role(auth.uid(),'admin'));
create policy "rag insert" on public.rag_questions for insert with check (auth.uid() is null or auth.uid() = user_id);
create policy "rag admin all" on public.rag_questions for all using (public.has_role(auth.uid(),'admin')) with check (public.has_role(auth.uid(),'admin'));

-- Vector search RPC
create or replace function public.match_post_chunks(
  query_embedding vector(768),
  match_count int default 8,
  filter_post_id uuid default null
)
returns table (
  id uuid,
  post_id uuid,
  idx int,
  content text,
  similarity float
)
language sql stable
as $$
  select c.id, c.post_id, c.idx, c.content,
         1 - (c.embedding <=> query_embedding) as similarity
  from public.post_chunks c
  join public.posts p on p.id = c.post_id
  where p.status = 'published'
    and (filter_post_id is null or c.post_id = filter_post_id)
  order by c.embedding <=> query_embedding
  limit match_count;
$$;

create or replace function public.match_posts(
  query_embedding vector(768),
  match_count int default 5,
  similarity_threshold float default 0.0
)
returns table (id uuid, title text, similarity float)
language sql stable
as $$
  select p.id, p.title, 1 - (p.embedding <=> query_embedding) as similarity
  from public.posts p
  where p.embedding is not null
    and 1 - (p.embedding <=> query_embedding) >= similarity_threshold
  order by p.embedding <=> query_embedding
  limit match_count;
$$;
