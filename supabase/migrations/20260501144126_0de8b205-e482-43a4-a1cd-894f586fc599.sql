-- Fix search_path
create or replace function public.touch_updated_at()
returns trigger
language plpgsql
security invoker
set search_path = public
as $$
begin new.updated_at = now(); return new; end; $$;

create or replace function public.match_post_chunks(
  query_embedding vector(768),
  match_count int default 8,
  filter_post_id uuid default null
)
returns table (id uuid, post_id uuid, idx int, content text, similarity float)
language sql stable
security invoker
set search_path = public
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
security invoker
set search_path = public
as $$
  select p.id, p.title, 1 - (p.embedding <=> query_embedding) as similarity
  from public.posts p
  where p.embedding is not null
    and 1 - (p.embedding <=> query_embedding) >= similarity_threshold
  order by p.embedding <=> query_embedding
  limit match_count;
$$;

-- Revoke public execute on security definer functions
revoke execute on function public.has_role(uuid, public.app_role) from public, anon, authenticated;
grant execute on function public.has_role(uuid, public.app_role) to authenticated, service_role;

revoke execute on function public.handle_new_user() from public, anon, authenticated;

-- Move extensions out of public
create schema if not exists extensions;
alter extension vector set schema extensions;
alter extension pg_trgm set schema extensions;
