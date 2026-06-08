REVOKE EXECUTE ON FUNCTION public.match_post_chunks(extensions.vector, integer, uuid) FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.match_posts(extensions.vector, integer, double precision) FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.match_post_chunks(extensions.vector, integer, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.match_posts(extensions.vector, integer, double precision) TO service_role;