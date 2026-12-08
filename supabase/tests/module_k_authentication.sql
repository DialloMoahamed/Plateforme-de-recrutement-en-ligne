-- ============================================================
-- Tests du module K : authentification et récupération (REC-02, REC-03, cahier §5.2, §9.2)
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_k_authentication.sql
--
-- Fixtures : comptes @test.invalid et empreintes « kt- ». Les assertions sont
-- limitées à ces données ; la politique MFA est modifiée dans la
-- transaction puis annulée.
-- ============================================================

begin;

create schema tap;
grant usage on schema tap to public;

create function tap.ok(p_condition boolean, p_name text)
returns void language plpgsql as $$
begin
    if p_condition is not true then
        raise exception 'ECHEC : %', p_name;
    end if;
    raise notice 'OK    : %', p_name;
end;
$$;

create function tap.refused(p_sql text, p_name text)
returns void language plpgsql as $$
begin
    begin
        execute p_sql;
    exception when others then
        raise notice 'OK    : % (refusé : %)', p_name, left(sqlerrm, 70);
        return;
    end;
    raise exception 'ECHEC : % — l''opération a été acceptée', p_name;
end;
$$;

create function tap.login(p_user uuid)
returns void language plpgsql as $$
begin
    perform set_config('request.jwt.claims',
        json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
    perform set_config('role', 'authenticated', true);
end;
$$;

create function tap.login(p_user uuid, p_aal text)
returns void language plpgsql as $$
begin
    perform set_config('request.jwt.claims',
        json_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal)::text, true);
    perform set_config('role', 'authenticated', true);
end;
$$;


-- ------------------------------------------------------------
-- Jeu de données fictif
-- ------------------------------------------------------------
--   c1 candidat (contacts non vérifiés)   c2 candidat vérifié
--   sa super administrateur               ra administrateur recrutement
--   ev évaluateur

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('c1000000-0000-0000-0000-000000000001', 'kt-c1@test.invalid', '22770009001', null, null, '{}'),
    ('c2000000-0000-0000-0000-000000000002', 'kt-c2@test.invalid', '22770009002', now(), now(), '{}'),
    ('a1000000-0000-0000-0000-000000000001', 'kt-sa@test.invalid', '22770009003', now(), now(), '{}'),
    ('a2000000-0000-0000-0000-000000000002', 'kt-ra@test.invalid', '22770009004', now(), now(), '{}'),
    ('a3000000-0000-0000-0000-000000000003', 'kt-ev@test.invalid', '22770009005', now(), now(), '{}');

insert into public.user_roles (user_id, role_code)
values
    ('a1000000-0000-0000-0000-000000000001', 'super_admin'),
    ('a2000000-0000-0000-0000-000000000002', 'recruitment_admin'),
    ('a3000000-0000-0000-0000-000000000003', 'evaluator');

-- ============================================================
-- K01 : unicité des coordonnées sur les profils
-- ============================================================

select tap.ok(
    (select count(*) = 5 from public.profiles where email like 'kt-%@test.invalid'),
    'K01a les profils de test sont créés par le déclencheur');

select tap.refused(
    $$insert into auth.users (id, email, phone, raw_user_meta_data)
      values ('d1000000-0000-0000-0000-000000000001', 'KT-C1@test.invalid', '22770009100', '{}')$$,
    'K01b e-mail identique à la casse près refusé sur profiles');

select tap.refused(
    $$insert into auth.users (id, email, phone, raw_user_meta_data)
      values ('d2000000-0000-0000-0000-000000000002', 'kt-autre@test.invalid', '22770009001', '{}')$$,
    'K01c téléphone déjà utilisé refusé sur profiles');

insert into auth.users (id, email, phone, raw_user_meta_data)
values
    ('d3000000-0000-0000-0000-000000000003', 'kt-np1@test.invalid', null, '{}'),
    ('d4000000-0000-0000-0000-000000000004', 'kt-np2@test.invalid', null, '{}');

select tap.ok(
    (select count(*) = 2 from public.profiles where email in ('kt-np1@test.invalid','kt-np2@test.invalid')),
    'K01d deux comptes sans téléphone sont acceptés');

-- ============================================================
-- K02 : privilèges
-- ============================================================

select tap.login('c2000000-0000-0000-0000-000000000002');
select tap.refused($$select count(*) from public.auth_attempts$$,
    'K02a un candidat ne lit pas auth_attempts');
select tap.refused($$insert into public.auth_attempts (scope, subject_hash, ip_hash) values ('login','kt-xxxxxxxx','kt-yyyyyyyy')$$,
    'K02b un candidat n''écrit pas dans auth_attempts');
select tap.refused($$select * from public.auth_throttle_begin('login','kt-xxxxxxxx','kt-yyyyyyyy')$$,
    'K02c un candidat n''exécute pas auth_throttle_begin');
select tap.refused($$select public.check_contact_availability('kt-c1@test.invalid', null)$$,
    'K02d un candidat n''exécute pas check_contact_availability');
select tap.refused($$select public.auth_purge_attempts()$$,
    'K02e un candidat n''exécute pas auth_purge_attempts');
select tap.refused($$select public.auth_record_throttled('login','{}')$$,
    'K02f un candidat n''exécute pas auth_record_throttled');
select tap.ok((select count(*) = 0 from public.mfa_policy),
    'K02g un candidat ne voit aucune ligne de la politique MFA');
select tap.refused($$update public.mfa_policy set required = true$$,
    'K02h un candidat ne modifie pas la politique MFA');
reset role;

set local role anon;
select tap.refused($$select count(*) from public.auth_attempts$$, 'K02i anonyme : auth_attempts');
select tap.refused($$select * from public.auth_throttle_begin('login','kt-xxxxxxxx','kt-yyyyyyyy')$$, 'K02j anonyme : throttle');
select tap.refused($$select public.check_contact_availability('kt-c1@test.invalid', null)$$, 'K02k anonyme : contrôle de coordonnées');
select tap.refused($$select public.my_account_status()$$, 'K02l anonyme : my_account_status');
select tap.refused($$select public.admin_set_mfa_requirement('evaluator', true)$$, 'K02m anonyme : admin_set_mfa_requirement');
reset role;

-- ============================================================
-- K03 : limitation des tentatives (service_role)
-- ============================================================

select set_config('role', 'service_role', true);

select tap.ok(
    (select bool_and(allowed) from (
        select (public.auth_throttle_begin('login', 'kt-subject-1', 'kt-iphash-' || g)).allowed
        from generate_series(1, 5) g) t),
    'K03a login : 5 tentatives acceptées');

select tap.ok(
    (select not allowed and retry_after_seconds between 1 and 900
       from public.auth_throttle_begin('login', 'kt-subject-1', 'kt-iphash-9')),
    'K03b login : 6e tentative bloquée avec un délai d''attente borné');

select tap.ok(
    (select allowed from public.auth_throttle_begin('login', 'kt-subject-2', 'kt-iphash-8')),
    'K03c login : un autre compte n''est pas affecté');

select public.auth_throttle_release('login', 'kt-subject-1');
select tap.ok(
    (select allowed from public.auth_throttle_begin('login', 'kt-subject-1', 'kt-iphash-7')),
    'K03d login : une connexion réussie remet le compteur à zéro');

select tap.ok(
    (select bool_and(allowed) from (
        select (public.auth_throttle_begin('login', 'kt-ipsubj-' || g, 'kt-iphash-same')).allowed
        from generate_series(1, 30) g) t),
    'K03e login : 30 tentatives depuis une IP acceptées');
select tap.ok(
    (select not allowed from public.auth_throttle_begin('login', 'kt-ipsubj-new', 'kt-iphash-same')),
    'K03f login : la 31e tentative depuis la même IP est bloquée');

select tap.ok(
    (select bool_and(allowed) from (
        select (public.auth_throttle_begin('recovery', 'kt-rec-1', 'kt-riphash-' || g)).allowed
        from generate_series(1, 3) g) t),
    'K03g récupération : 3 demandes acceptées');
select tap.ok(
    (select not allowed from public.auth_throttle_begin('recovery', 'kt-rec-1', 'kt-riphash-4')),
    'K03h récupération : la 4e demande est bloquée');

select tap.ok(
    (select bool_and(allowed) from (
        select (public.auth_throttle_begin('contact_check', 'kt-ccheck-' || g, 'kt-cipaddr')).allowed
        from generate_series(1, 10) g) t),
    'K03i contrôle de coordonnées : 10 contrôles acceptés');
select tap.ok(
    (select not allowed from public.auth_throttle_begin('contact_check', 'kt-ccheck-new', 'kt-cipaddr')),
    'K03j contrôle de coordonnées : le 11e est bloqué');

select tap.refused($$select * from public.auth_throttle_begin('inconnu', 'kt-subject-1', 'kt-iphash-1')$$,
    'K03k portée inconnue refusée');

select tap.refused($$select * from public.auth_throttle_begin('login', 'court', 'kt-iphash-1')$$,
    'K03l empreinte trop courte refusée');

reset role;
-- vieillir les tentatives de test puis purger
update public.auth_attempts set created_at = now() - interval '8 days'
 where subject_hash like 'kt-%';
select set_config('role', 'service_role', true);
select tap.ok((select public.auth_purge_attempts() >= 10), 'K03m la purge supprime les anciennes tentatives');
select tap.ok(
    (select count(*) = 0 from public.auth_attempts where subject_hash like 'kt-%'),
    'K03n plus aucune tentative de test après purge');

select public.auth_record_throttled('login', '{"ip":"10.0.0.0","user_agent":"kt-agent"}');
reset role;
select tap.ok(
    (select count(*) = 1 from public.audit_logs
      where action = 'auth.throttled' and actor_type = 'system'
        and outcome = 'denied' and context ->> 'user_agent' = 'kt-agent'),
    'K03o un blocage est journalisé (système, refusé, sans e-mail)');

-- ============================================================
-- K04 : contrôle « déjà utilisé » (service_role)
-- ============================================================

select set_config('role', 'service_role', true);

select tap.ok(
    (select (r ->> 'email_taken')::boolean and (r ->> 'phone_taken')::boolean
       from (select public.check_contact_availability(' KT-C1@Test.Invalid ', '+227 70 00 90 01') r) x),
    'K04a e-mail (casse, espaces) et téléphone (format) reconnus comme déjà utilisés');
select tap.ok(
    (select not (r ->> 'email_taken')::boolean and not (r ->> 'phone_taken')::boolean
       from (select public.check_contact_availability('kt-libre@test.invalid', '22770009999') r) x),
    'K04b coordonnées libres reconnues comme disponibles');
select tap.ok(
    (select (r ->> 'email_taken')::boolean and (r -> 'phone_taken') = 'null'::jsonb
       from (select public.check_contact_availability('kt-c2@test.invalid', null) r) x),
    'K04c contrôle de l''e-mail seul : le téléphone n''est pas évalué');
select tap.refused($$select public.check_contact_availability(null, null)$$,
    'K04d appel sans aucune coordonnée refusé');
reset role;

-- ============================================================
-- K05 : état du compte
-- ============================================================

select tap.login('c1000000-0000-0000-0000-000000000001');
select tap.ok(
    (select not (s ->> 'contacts_verified')::boolean
        and not (s ->> 'email_verified')::boolean
        and not (s ->> 'phone_verified')::boolean
        and not (s ->> 'is_staff')::boolean
        and s ->> 'aal' = 'aal1'
       from (select public.my_account_status() s) x),
    'K05a candidat aux coordonnées non vérifiées : état correct');
reset role;

update auth.users set email_confirmed_at = now()
 where id = 'c1000000-0000-0000-0000-000000000001';
select tap.login('c1000000-0000-0000-0000-000000000001');
select tap.ok(
    (select (s ->> 'email_verified')::boolean
        and not (s ->> 'phone_verified')::boolean
        and not (s ->> 'contacts_verified')::boolean
       from (select public.my_account_status() s) x),
    'K05b l''e-mail seul vérifié ne suffit pas (vérification séparée)');
reset role;

update auth.users set phone_confirmed_at = now()
 where id = 'c1000000-0000-0000-0000-000000000001';
select tap.login('c1000000-0000-0000-0000-000000000001');
select tap.ok(
    (select (s ->> 'contacts_verified')::boolean
       from (select public.my_account_status() s) x),
    'K05c les deux coordonnées vérifiées : contacts_verified vrai');
reset role;

select tap.login('a2000000-0000-0000-0000-000000000002');
select tap.ok(
    (select (s ->> 'is_staff')::boolean and not (s ->> 'mfa_required')::boolean
       from (select public.my_account_status() s) x),
    'K05d personnel : is_staff vrai, MFA non exigée par défaut');
reset role;

-- ============================================================
-- K06 : politique MFA (D13 : aucune exigence par défaut)
-- ============================================================

select tap.ok(
    (select count(*) = (select count(*) from public.roles where code <> 'candidate')
       from public.mfa_policy),
    'K06a la politique MFA couvre tous les rôles du personnel');
select tap.ok(
    (select not exists (select 1 from public.mfa_policy where role_code = 'candidate')),
    'K06b le rôle candidat n''est pas concerné par la politique');

select tap.login('a2000000-0000-0000-0000-000000000002', 'aal1');
select tap.ok((select private.has_permission('offers.manage')),
    'K06c sans exigence, un administrateur en aal1 garde ses droits');
reset role;

-- le super administrateur en aal1 ne peut pas exiger la MFA (auto-verrouillage)
select tap.login('a1000000-0000-0000-0000-000000000001', 'aal1');
select tap.ok((select private.has_permission('roles.manage')), 'K06d super administrateur : roles.manage');
select tap.refused($$select public.admin_set_mfa_requirement('recruitment_admin', true)$$,
    'K06e exiger la MFA depuis une session aal1 est refusé');
reset role;

-- un non super administrateur ne peut pas modifier la politique
select tap.login('a2000000-0000-0000-0000-000000000002', 'aal2');
select tap.refused($$select public.admin_set_mfa_requirement('recruitment_admin', true)$$,
    'K06f un administrateur recrutement ne modifie pas la politique MFA');
reset role;
select tap.login('a3000000-0000-0000-0000-000000000003', 'aal2');
select tap.refused($$select public.admin_set_mfa_requirement('evaluator', true)$$,
    'K06g un évaluateur ne modifie pas la politique MFA');
reset role;

-- activation par le super administrateur en aal2
select tap.login('a1000000-0000-0000-0000-000000000001', 'aal2');
select public.admin_set_mfa_requirement('recruitment_admin', true);
select tap.ok((select required from public.mfa_policy where role_code = 'recruitment_admin'),
    'K06h le super administrateur en aal2 exige la MFA pour recruitment_admin');
select tap.refused($$select public.admin_set_mfa_requirement('candidate', true)$$,
    'K06i le rôle candidat ne peut pas être soumis à la politique');
select tap.refused($$select public.admin_set_mfa_requirement('role_inexistant', true)$$,
    'K06j un rôle inconnu est refusé');
select tap.refused($$update public.mfa_policy set required = false where role_code = 'recruitment_admin'$$,
    'K06k écriture directe dans la politique refusée (RLS / privilèges)');
select tap.ok((select count(*) >= 1 from public.mfa_policy),
    'K06l le super administrateur lit la politique');
reset role;

select tap.login('a2000000-0000-0000-0000-000000000002', 'aal1');
select tap.ok((select not private.has_permission('offers.manage')),
    'K06m MFA exigée : administrateur recrutement en aal1 sans droits');
select tap.ok(
    (select s ->> 'aal' = 'aal1' and (s ->> 'mfa_required')::boolean
       from (select public.my_account_status() s) x),
    'K06n l''état du compte signale que la MFA est exigée');
reset role;

select tap.login('a2000000-0000-0000-0000-000000000002', 'aal2');
select tap.ok((select private.has_permission('offers.manage')),
    'K06o MFA exigée : administrateur recrutement en aal2 retrouve ses droits');
reset role;

select tap.login('a3000000-0000-0000-0000-000000000003', 'aal1');
select tap.ok((select private.has_permission('applications.evaluate')),
    'K06p un rôle sans exigence n''est pas affecté');
reset role;

select tap.login('c2000000-0000-0000-0000-000000000002', 'aal1');
select tap.ok((select count(*) = 0 from public.audit_logs),
    'K06q le candidat ne lit pas le journal');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
      where action = 'security.mfa_policy_changed'
        and actor_id = 'a1000000-0000-0000-0000-000000000001'
        and metadata ->> 'role_code' = 'recruitment_admin'
        and metadata ->> 'required_after' = 'true'),
    'K06r le changement de politique est journalisé');

-- désactivation : retour au comportement initial
select tap.login('a1000000-0000-0000-0000-000000000001', 'aal2');
select public.admin_set_mfa_requirement('recruitment_admin', false);
reset role;
select tap.login('a2000000-0000-0000-0000-000000000002', 'aal1');
select tap.ok((select private.has_permission('offers.manage')),
    'K06s politique levée : l''administrateur en aal1 retrouve ses droits');
reset role;

select 'MODULE K : tous les tests SQL ont réussi.' as result;
rollback;
