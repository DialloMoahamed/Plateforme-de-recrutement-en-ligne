-- Vide les tables de données du schéma public d'une base FRAÎCHE (migrations
-- appliquées) avant le chargement d'une sauvegarde. Les migrations insèrent
-- des données de référence (rôles, permissions, modèles de notification…) que
-- la sauvegarde contient déjà : sans ce nettoyage le chargement échouerait
-- sur des clés dupliquées.
--
-- session_replication_role = replica désactive les déclencheurs (dont ceux qui
-- protègent le journal d'audit) pour cette session uniquement.
set session_replication_role = replica;

do $$
declare
    r record;
begin
    for r in
        select tablename from pg_tables where schemaname = 'public'
    loop
        execute format('truncate table public.%I restart identity cascade', r.tablename);
    end loop;
end
$$;

reset session_replication_role;
