-- ============================================================
-- Tests du module A : affectations et gestion des comptes du personnel
--
-- Exécution (base locale, aucune donnée conservée : tout est annulé) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_a_assignments.sql
--
-- Le script s'arrête à la première assertion en échec.
-- Il crée des comptes fictifs dans une transaction annulée à la fin ;
-- les comptes et données de test existants ne sont pas modifiés.
-- ============================================================

begin;

-- ------------------------------------------------------------
-- Jeu de données fictif
-- ------------------------------------------------------------

-- Identifiants fixes pour lisibilité.
--   a1000000... super administrateur
--   a2000000... super administrateur n°2
--   a3000000... administrateur recrutement
--   a4000000... évaluateur 1
--   a5000000... évaluateur 2
--   a6000000... observateur
--   a7000000... évaluateur 3 (également candidat de son propre dossier)
--   b1000000... candidat 1
--   b2000000... candidat 2

insert into auth.users (id, email, phone, email_confirmed_at, phone_confirmed_at)
values
    ('a1000000-0000-0000-0000-000000000001', 'sa1@test.invalid',  '+22790000001', now(), now()),
    ('a2000000-0000-0000-0000-000000000002', 'sa2@test.invalid',  '+22790000002', now(), now()),
    ('a3000000-0000-0000-0000-000000000003', 'ra@test.invalid',   '+22790000003', now(), now()),
    ('a4000000-0000-0000-0000-000000000004', 'ev1@test.invalid',  '+22790000004', now(), now()),
    ('a5000000-0000-0000-0000-000000000005', 'ev2@test.invalid',  '+22790000005', now(), now()),
    ('a6000000-0000-0000-0000-000000000006', 'ob@test.invalid',   '+22790000006', now(), now()),
    ('a7000000-0000-0000-0000-000000000007', 'ev3@test.invalid',  '+22790000007', now(), now()),
    ('b1000000-0000-0000-0000-000000000001', 'c1@test.invalid',   '+22790000011', now(), now()),
    ('b2000000-0000-0000-0000-000000000002', 'c2@test.invalid',   '+22790000012', now(), now());

-- Le trigger d'inscription a attribué le rôle candidat à chacun.
-- Les rôles du personnel sont attribués ici directement (en tant
-- que propriétaire de la base), jamais par inscription publique.
insert into public.user_roles (user_id, role_code)
values
    ('a1000000-0000-0000-0000-000000000001', 'super_admin'),
    ('a2000000-0000-0000-0000-000000000002', 'super_admin'),
    ('a3000000-0000-0000-0000-000000000003', 'recruitment_admin'),
    ('a4000000-0000-0000-0000-000000000004', 'evaluator'),
    ('a5000000-0000-0000-0000-000000000005', 'evaluator'),
    ('a6000000-0000-0000-0000-000000000006', 'observer'),
    ('a7000000-0000-0000-0000-000000000007', 'evaluator');

insert into public.recruitment_offers (id, reference, title, description)
values
    ('c1000000-0000-0000-0000-000000000001', 'TEST-A-001', 'Offre test A1', 'Description'),
    ('c2000000-0000-0000-0000-000000000002', 'TEST-A-002', 'Offre test A2', 'Description');

-- Candidatures déjà soumises (insertion directe : le test porte sur
-- les affectations, pas sur le parcours de soumission).
insert into public.applications (
    id, offer_id, candidate_id, status, recruitment_period, submitted_at,
    candidate_snapshot, offer_snapshot, required_documents_snapshot, form_fields_snapshot,
    evaluation_criteria_snapshot
)
values
    ('d1000000-0000-0000-0000-000000000001',
     'c1000000-0000-0000-0000-000000000001',
     'b1000000-0000-0000-0000-000000000001',
     'under_review',
     tstzrange(now() - interval '10 days', now() + interval '10 days', '[)'), now(),
     '{}', '{}', '[]', '[]', '[{"criterion_key":"test"}]'),
    ('d2000000-0000-0000-0000-000000000002',
     'c1000000-0000-0000-0000-000000000001',
     'b2000000-0000-0000-0000-000000000002',
     'under_review',
     tstzrange(now() - interval '10 days', now() + interval '10 days', '[)'), now(),
     '{}', '{}', '[]', '[]', '[{"criterion_key":"test"}]'),
    -- Dossier dont le candidat est lui-même évaluateur.
    ('d3000000-0000-0000-0000-000000000003',
     'c2000000-0000-0000-0000-000000000002',
     'a7000000-0000-0000-0000-000000000007',
     'under_review',
     tstzrange(now() - interval '10 days', now() + interval '10 days', '[)'), now(),
     '{}', '{}', '[]', '[]', '[{"criterion_key":"test"}]');

-- Brouillon.
insert into public.applications (id, offer_id, candidate_id, status)
values ('d4000000-0000-0000-0000-000000000004',
        'c2000000-0000-0000-0000-000000000002',
        'b2000000-0000-0000-0000-000000000002',
        'draft');


-- ------------------------------------------------------------
-- T01 : l'administrateur recrutement attribue un dossier
-- ------------------------------------------------------------
do $$
declare
    v_id uuid;
    v_id2 uuid;
begin
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);

    v_id := public.admin_assign_application(
        'd1000000-0000-0000-0000-000000000001',
        'a4000000-0000-0000-0000-000000000004', 'evaluator');

    -- Idempotence : même identifiant, aucune ligne en double.
    v_id2 := public.admin_assign_application(
        'd1000000-0000-0000-0000-000000000001',
        'a4000000-0000-0000-0000-000000000004', 'evaluator');

    reset role;

    if v_id is null or v_id <> v_id2 then
        raise exception 'T01 ECHEC : attribution non idempotente';
    end if;

    if (select count(*) from public.application_assignments
        where application_id = 'd1000000-0000-0000-0000-000000000001') <> 1 then
        raise exception 'T01 ECHEC : nombre d''attributions inattendu';
    end if;

    raise notice 'T01 OK : attribution et idempotence';
end $$;


-- ------------------------------------------------------------
-- T02 : refus des attributions invalides
-- ------------------------------------------------------------
do $$
declare
    v_refused boolean;
begin
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);

    -- Agent sans le rôle demandé (ev1 n'est pas observateur).
    v_refused := false;
    begin
        perform public.admin_assign_application(
            'd1000000-0000-0000-0000-000000000001',
            'a4000000-0000-0000-0000-000000000004', 'observer');
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T02a ECHEC : attribution sans rôle acceptée';
    end if;

    -- Brouillon.
    v_refused := false;
    begin
        perform public.admin_assign_application(
            'd4000000-0000-0000-0000-000000000004',
            'a4000000-0000-0000-0000-000000000004', 'evaluator');
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T02b ECHEC : attribution d''un brouillon acceptée';
    end if;

    -- Dossier du candidat lui-même.
    v_refused := false;
    begin
        perform public.admin_assign_application(
            'd3000000-0000-0000-0000-000000000003',
            'a7000000-0000-0000-0000-000000000007', 'evaluator');
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T02c ECHEC : auto-affectation acceptée';
    end if;

    -- Type invalide.
    v_refused := false;
    begin
        perform public.admin_assign_application(
            'd1000000-0000-0000-0000-000000000001',
            'a4000000-0000-0000-0000-000000000004', 'candidate');
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T02d ECHEC : type invalide accepté';
    end if;

    -- Dossier inexistant.
    v_refused := false;
    begin
        perform public.admin_assign_application(
            gen_random_uuid(),
            'a4000000-0000-0000-0000-000000000004', 'evaluator');
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T02e ECHEC : dossier inexistant accepté';
    end if;

    reset role;
    raise notice 'T02 OK : attributions invalides refusées';
end $$;


-- ------------------------------------------------------------
-- T03 : profils non autorisés (évaluateur, observateur, candidat, anonyme)
-- ------------------------------------------------------------
do $$
declare
    v_user text;
    v_refused boolean;
begin
    foreach v_user in array array[
        'a4000000-0000-0000-0000-000000000004',  -- évaluateur
        'a6000000-0000-0000-0000-000000000006',  -- observateur
        'b1000000-0000-0000-0000-000000000001'   -- candidat
    ]
    loop
        set local role authenticated;
        perform set_config('request.jwt.claims',
            json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

        v_refused := false;
        begin
            perform public.admin_assign_application(
                'd2000000-0000-0000-0000-000000000002',
                'a5000000-0000-0000-0000-000000000005', 'evaluator');
        exception when others then v_refused := true; end;
        if not v_refused then
            raise exception 'T03 ECHEC : % a pu attribuer un dossier', v_user;
        end if;

        v_refused := false;
        begin
            perform public.admin_set_staff_account_active(
                'a5000000-0000-0000-0000-000000000005', false, 'tentative');
        exception when others then v_refused := true; end;
        if not v_refused then
            raise exception 'T03 ECHEC : % a pu désactiver un compte', v_user;
        end if;

        v_refused := false;
        begin
            perform * from public.admin_list_staff();
        exception when others then v_refused := true; end;
        if not v_refused then
            raise exception 'T03 ECHEC : % a pu lister le personnel', v_user;
        end if;

        reset role;
    end loop;

    -- Administrateur recrutement : peut attribuer mais pas gérer les comptes.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
    v_refused := false;
    begin
        perform public.admin_set_staff_account_active(
            'a5000000-0000-0000-0000-000000000005', false, 'tentative');
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T03 ECHEC : administrateur recrutement a désactivé un compte';
    end if;
    reset role;

    -- Anonyme.
    set local role anon;
    v_refused := false;
    begin
        perform public.admin_assign_application(
            'd2000000-0000-0000-0000-000000000002',
            'a5000000-0000-0000-0000-000000000005', 'evaluator');
    exception when others then v_refused := true; end;
    reset role;
    if not v_refused then
        raise exception 'T03 ECHEC : un anonyme a pu attribuer un dossier';
    end if;

    raise notice 'T03 OK : profils non autorisés refusés';
end $$;


-- ------------------------------------------------------------
-- T04 : écritures directes interdites sur les attributions
-- ------------------------------------------------------------
do $$
declare
    v_refused boolean;
begin
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);

    v_refused := false;
    begin
        insert into public.application_assignments (application_id, user_id, assignment_type)
        values ('d2000000-0000-0000-0000-000000000002',
                'a5000000-0000-0000-0000-000000000005', 'evaluator');
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T04a ECHEC : insertion directe acceptée';
    end if;

    v_refused := false;
    begin
        delete from public.application_assignments;
        if found then
            raise exception 'T04b ECHEC : suppression directe effectuée';
        end if;
        v_refused := true;
    exception when insufficient_privilege then v_refused := true; end;
    if not v_refused then
        raise exception 'T04b ECHEC : suppression directe acceptée';
    end if;

    v_refused := false;
    begin
        update public.application_assignments set is_active = false;
    exception when insufficient_privilege then v_refused := true; end;
    if not v_refused then
        raise exception 'T04c ECHEC : mise à jour directe acceptée';
    end if;

    reset role;
    raise notice 'T04 OK : écritures directes interdites';
end $$;


-- ------------------------------------------------------------
-- T05 : visibilité des dossiers selon l'affectation
-- ------------------------------------------------------------
do $$
declare
    v_count integer;
begin
    -- Observateur affecté au dossier 1 (via la fonction).
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
    perform public.admin_assign_application(
        'd1000000-0000-0000-0000-000000000001',
        'a6000000-0000-0000-0000-000000000006', 'observer');
    reset role;

    -- Évaluateur 1 : dossier 1 visible, dossier 2 invisible.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a4000000-0000-0000-0000-000000000004","role":"authenticated"}', true);
    select count(*) into v_count from public.applications
        where id = 'd1000000-0000-0000-0000-000000000001';
    if v_count <> 1 then raise exception 'T05a ECHEC : dossier attribué invisible'; end if;
    select count(*) into v_count from public.applications
        where id = 'd2000000-0000-0000-0000-000000000002';
    if v_count <> 0 then raise exception 'T05b ECHEC : dossier non attribué visible'; end if;
    if not private.can_evaluate_application('d1000000-0000-0000-0000-000000000001') then
        raise exception 'T05c ECHEC : évaluateur affecté ne peut pas évaluer';
    end if;
    if private.can_evaluate_application('d2000000-0000-0000-0000-000000000002') then
        raise exception 'T05d ECHEC : évaluation d''un dossier non attribué';
    end if;
    reset role;

    -- Évaluateur 2 (aucune affectation) : aucun dossier.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a5000000-0000-0000-0000-000000000005","role":"authenticated"}', true);
    select count(*) into v_count from public.applications;
    if v_count <> 0 then raise exception 'T05e ECHEC : évaluateur sans affectation voit % dossier(s)', v_count; end if;
    reset role;

    -- Observateur : voit le dossier 1, ne peut pas évaluer.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a6000000-0000-0000-0000-000000000006","role":"authenticated"}', true);
    select count(*) into v_count from public.applications;
    if v_count <> 1 then raise exception 'T05f ECHEC : observateur voit % dossier(s)', v_count; end if;
    if private.can_evaluate_application('d1000000-0000-0000-0000-000000000001') then
        raise exception 'T05g ECHEC : un observateur peut évaluer';
    end if;
    reset role;

    -- Administrateur recrutement : tous les dossiers.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
    select count(*) into v_count from public.applications;
    if v_count < 4 then raise exception 'T05h ECHEC : administrateur voit % dossier(s)', v_count; end if;
    reset role;

    -- Candidat 1 : son dossier uniquement.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"b1000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
    select count(*) into v_count from public.applications;
    if v_count <> 1 then raise exception 'T05i ECHEC : candidat voit % dossier(s)', v_count; end if;
    reset role;

    raise notice 'T05 OK : visibilité des dossiers selon rôle et affectation';
end $$;


-- ------------------------------------------------------------
-- T06 : désactivation puis réactivation d'une affectation
-- ------------------------------------------------------------
do $$
declare
    v_assignment uuid;
    v_count integer;
    v_refused boolean;
begin
    select id into v_assignment from public.application_assignments
    where application_id = 'd1000000-0000-0000-0000-000000000001'
      and user_id = 'a4000000-0000-0000-0000-000000000004';

    -- L'évaluateur ne peut pas désactiver sa propre affectation.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a4000000-0000-0000-0000-000000000004","role":"authenticated"}', true);
    v_refused := false;
    begin
        perform public.admin_set_assignment_active(v_assignment, false, 'tentative');
    exception when others then v_refused := true; end;
    reset role;
    if not v_refused then
        raise exception 'T06a ECHEC : évaluateur a désactivé son affectation';
    end if;

    -- Motif obligatoire.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
    v_refused := false;
    begin
        perform public.admin_set_assignment_active(v_assignment, false, null);
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T06b ECHEC : désactivation sans motif acceptée';
    end if;

    perform public.admin_set_assignment_active(v_assignment, false, 'Conflit d''intérêts déclaré');
    reset role;

    -- Droits immédiatement retirés.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a4000000-0000-0000-0000-000000000004","role":"authenticated"}', true);
    select count(*) into v_count from public.applications;
    if v_count <> 0 then raise exception 'T06c ECHEC : dossier encore visible après désactivation'; end if;
    if private.can_evaluate_application('d1000000-0000-0000-0000-000000000001') then
        raise exception 'T06d ECHEC : évaluation possible après désactivation';
    end if;
    reset role;

    -- Réactivation.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
    perform public.admin_set_assignment_active(v_assignment, true, null);
    reset role;

    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a4000000-0000-0000-0000-000000000004","role":"authenticated"}', true);
    select count(*) into v_count from public.applications;
    if v_count <> 1 then raise exception 'T06e ECHEC : dossier invisible après réactivation'; end if;
    reset role;

    -- Journalisation distincte.
    if (select count(*) from public.audit_logs
        where action = 'application.assignment_deactivated'
          and entity_id = v_assignment) <> 1 then
        raise exception 'T06f ECHEC : désactivation non journalisée';
    end if;
    if (select count(*) from public.audit_logs
        where action = 'application.assignment_reactivated'
          and entity_id = v_assignment) <> 1 then
        raise exception 'T06g ECHEC : réactivation non journalisée';
    end if;
    if (select actor_id from public.audit_logs
        where action = 'application.assignment_deactivated'
          and entity_id = v_assignment) <> 'a3000000-0000-0000-0000-000000000003' then
        raise exception 'T06h ECHEC : auteur de la désactivation incorrect';
    end if;

    raise notice 'T06 OK : désactivation, réactivation, journal';
end $$;


-- ------------------------------------------------------------
-- T07 : retrait de rôle -> affectations désactivées, sans résurrection
-- ------------------------------------------------------------
do $$
declare
    v_count integer;
begin
    -- Le super administrateur retire le rôle évaluateur d'ev1.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a1000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
    perform public.admin_revoke_user_role(
        'a4000000-0000-0000-0000-000000000004', 'evaluator');
    reset role;

    if (select is_active from public.application_assignments
        where application_id = 'd1000000-0000-0000-0000-000000000001'
          and user_id = 'a4000000-0000-0000-0000-000000000004') then
        raise exception 'T07a ECHEC : affectation restée active après retrait du rôle';
    end if;

    -- Le rôle est ré-attribué : l'ancienne affectation ne revient pas.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a1000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
    perform public.admin_assign_user_role(
        'a4000000-0000-0000-0000-000000000004', 'evaluator');
    reset role;

    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a4000000-0000-0000-0000-000000000004","role":"authenticated"}', true);
    select count(*) into v_count from public.applications;
    reset role;
    if v_count <> 0 then
        raise exception 'T07b ECHEC : ancienne affectation ressuscitée (% dossier(s))', v_count;
    end if;

    -- Une nouvelle attribution explicite la réactive.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
    perform public.admin_assign_application(
        'd1000000-0000-0000-0000-000000000001',
        'a4000000-0000-0000-0000-000000000004', 'evaluator');
    reset role;

    if (select count(*) from public.application_assignments
        where application_id = 'd1000000-0000-0000-0000-000000000001'
          and user_id = 'a4000000-0000-0000-0000-000000000004'
          and is_active) <> 1 then
        raise exception 'T07c ECHEC : réattribution explicite impossible';
    end if;

    raise notice 'T07 OK : cascade au retrait de rôle sans résurrection';
end $$;


-- ------------------------------------------------------------
-- T08 : désactivation d'un compte du personnel
-- ------------------------------------------------------------
do $$
declare
    v_refused boolean;
    v_count integer;
begin
    -- Affecter ev2 pour vérifier la cascade.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
    perform public.admin_assign_application(
        'd2000000-0000-0000-0000-000000000002',
        'a5000000-0000-0000-0000-000000000005', 'evaluator');
    reset role;

    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a1000000-0000-0000-0000-000000000001","role":"authenticated"}', true);

    -- Pas d'auto-désactivation.
    v_refused := false;
    begin
        perform public.admin_set_staff_account_active(
            'a1000000-0000-0000-0000-000000000001', false, 'test');
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T08a ECHEC : auto-désactivation acceptée';
    end if;

    -- Motif obligatoire.
    v_refused := false;
    begin
        perform public.admin_set_staff_account_active(
            'a5000000-0000-0000-0000-000000000005', false, null);
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T08b ECHEC : désactivation sans motif acceptée';
    end if;

    -- Un simple candidat n'est pas un compte du personnel.
    v_refused := false;
    begin
        perform public.admin_set_staff_account_active(
            'b1000000-0000-0000-0000-000000000001', false, 'test');
    exception when others then v_refused := true; end;
    if not v_refused then
        raise exception 'T08c ECHEC : désactivation d''un candidat acceptée';
    end if;

    perform public.admin_set_staff_account_active(
        'a5000000-0000-0000-0000-000000000005', false, 'Départ de l''agent');
    -- Idempotent.
    perform public.admin_set_staff_account_active(
        'a5000000-0000-0000-0000-000000000005', false, 'Départ de l''agent');
    reset role;

    -- ev2 perd ses permissions et ses affectations.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a5000000-0000-0000-0000-000000000005","role":"authenticated"}', true);
    if private.has_permission('applications.evaluate') then
        raise exception 'T08d ECHEC : permission conservée après désactivation';
    end if;
    select count(*) into v_count from public.applications;
    reset role;
    if v_count <> 0 then
        raise exception 'T08e ECHEC : dossiers visibles après désactivation';
    end if;

    if exists (select 1 from public.application_assignments
               where user_id = 'a5000000-0000-0000-0000-000000000005' and is_active) then
        raise exception 'T08f ECHEC : affectations actives après désactivation';
    end if;

    -- Impossible de réaffecter un compte désactivé.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
    v_refused := false;
    begin
        perform public.admin_assign_application(
            'd2000000-0000-0000-0000-000000000002',
            'a5000000-0000-0000-0000-000000000005', 'evaluator');
    exception when others then v_refused := true; end;
    reset role;
    if not v_refused then
        raise exception 'T08g ECHEC : affectation d''un compte désactivé acceptée';
    end if;

    -- Réactivation : les permissions reviennent, pas les affectations.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a1000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
    perform public.admin_set_staff_account_active(
        'a5000000-0000-0000-0000-000000000005', true, null);
    reset role;

    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a5000000-0000-0000-0000-000000000005","role":"authenticated"}', true);
    if not private.has_permission('applications.evaluate') then
        raise exception 'T08h ECHEC : permission non restaurée';
    end if;
    select count(*) into v_count from public.applications;
    reset role;
    if v_count <> 0 then
        raise exception 'T08i ECHEC : affectations restaurées automatiquement';
    end if;

    -- Journal.
    if (select count(*) from public.audit_logs
        where action = 'staff.account_deactivated'
          and entity_id = 'a5000000-0000-0000-0000-000000000005') <> 1 then
        raise exception 'T08j ECHEC : désactivation de compte non journalisée (ou en double)';
    end if;
    if (select count(*) from public.audit_logs
        where action = 'staff.account_reactivated'
          and entity_id = 'a5000000-0000-0000-0000-000000000005') <> 1 then
        raise exception 'T08k ECHEC : réactivation de compte non journalisée';
    end if;

    raise notice 'T08 OK : désactivation et réactivation de compte';
end $$;


-- ------------------------------------------------------------
-- T09 : super administrateurs
-- ------------------------------------------------------------
do $$
declare
    v_refused boolean;
begin
    -- sa1 désactive sa2 : autorisé, sa2 perd roles.manage.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a1000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
    perform public.admin_set_staff_account_active(
        'a2000000-0000-0000-0000-000000000002', false, 'Test de désactivation');
    reset role;

    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a2000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
    if private.has_permission('roles.manage') then
        raise exception 'T09a ECHEC : super administrateur désactivé conserve roles.manage';
    end if;
    v_refused := false;
    begin
        perform public.admin_set_staff_account_active(
            'a2000000-0000-0000-0000-000000000002', true, null);
    exception when others then v_refused := true; end;
    reset role;
    if not v_refused then
        raise exception 'T09b ECHEC : un compte désactivé s''est réactivé lui-même';
    end if;

    -- Seul un super administrateur actif peut réactiver.
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a1000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
    perform public.admin_set_staff_account_active(
        'a2000000-0000-0000-0000-000000000002', true, null);
    reset role;

    raise notice 'T09 OK : gestion des super administrateurs';
end $$;


-- ------------------------------------------------------------
-- T10 : consultation du personnel et rapport de cohérence
-- ------------------------------------------------------------
do $$
declare
    v_count integer;
begin
    set local role authenticated;
    perform set_config('request.jwt.claims',
        '{"sub":"a3000000-0000-0000-0000-000000000003","role":"authenticated"}', true);

    -- Seuls les comptes de test sont comptés : la base peut contenir
    -- d'autres membres du personnel.
    select count(*) into v_count
    from public.admin_list_staff('evaluator', true, 100, 0)
    where email like '%@test.invalid';
    if v_count <> 3 then
        raise exception 'T10a ECHEC : % évaluateur(s) de test listé(s), attendu 3', v_count;
    end if;

    -- Les candidats purs ne sont jamais listés.
    if exists (select 1 from public.admin_list_staff(null, true, 100, 0)
               where email like 'c%@test.invalid') then
        raise exception 'T10b ECHEC : un candidat apparaît dans la liste du personnel';
    end if;

    -- Pagination bornée.
    select count(*) into v_count from public.admin_list_staff(null, true, 2, 0);
    if v_count <> 2 then
        raise exception 'T10c ECHEC : pagination (% lignes)', v_count;
    end if;

    -- Le rapport de cohérence doit être vide.
    select count(*) into v_count
    from public.admin_assignment_consistency_report() as r
    where r.user_id in (select pr.id from public.profiles as pr where pr.email like '%@test.invalid');
    if v_count <> 0 then
        raise exception 'T10d ECHEC : % incohérence(s) détectée(s)', v_count;
    end if;

    -- Liste des attributions d'un dossier.
    select count(*) into v_count
    from public.admin_list_application_assignments('d1000000-0000-0000-0000-000000000001');
    if v_count < 2 then
        raise exception 'T10e ECHEC : attributions du dossier non listées';
    end if;

    reset role;
    raise notice 'T10 OK : consultation et cohérence';
end $$;

-- Aucune donnée n'est conservée.
rollback;

\echo 'TOUS LES TESTS DU MODULE A SONT PASSÉS'
