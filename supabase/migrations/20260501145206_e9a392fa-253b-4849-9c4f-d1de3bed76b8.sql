ALTER TYPE public.candidate_status ADD VALUE IF NOT EXISTS 'approved';

CREATE UNIQUE INDEX IF NOT EXISTS posts_slug_unique ON public.posts (slug);
CREATE INDEX IF NOT EXISTS posts_published_at_idx ON public.posts (published_at DESC) WHERE status = 'published';
CREATE INDEX IF NOT EXISTS agent_runs_started_idx ON public.agent_runs (started_at DESC);
CREATE INDEX IF NOT EXISTS candidates_status_cat_idx ON public.candidates (category_id, status);