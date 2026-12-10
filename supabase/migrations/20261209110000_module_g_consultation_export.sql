-- ============================================================
-- MODULE G : CONSULTATION, RECHERCHE ET EXPORT ADMINISTRATIF
-- (cahier des charges §5.5, §5.9, REC-08)
--
--   1. permission d'export (applications.export) ;
--   2. fiche de consultation d'un dossier soumis, réservée au personnel
--      habilité (get_application_detail) ;
--   3. journalisation de la prévisualisation d'une pièce ;
--   4. autorisation et journalisation des exports de listes.
--
-- Hypothèses provisoires : décisions D31 à D30 (docs/DECISIONS_CLIENT.md).
-- ============================================================


-- ============================================================
-- 1. PERMISSION D'EXPORT
-- ============================================================

insert into public.permissions (code, name, description)
values (
    'applications.export',
    'Exporter les listes de candidatures',
    'Exporter en XLSX ou PDF les listes de candidatures visibles.'
)
on conflict (code) do nothing;

insert into public.role_permissions (role_code, permission_code)
values
    ('super_admin', 'applications.export'),
    ('recruitment_admin', 'applications.export')
on conflict do nothing;


-- ============================================================
-- 2. FICHE DE CONSULTATION D'UN DOSSIER
-- ============================================================

-- SECURITY INVOKER : la RLS s'applique en plus du contrôle explicite
-- private.can_review_application. Les données du candidat viennent des
-- copies figées à la soumission, jamais du profil courant. Aucune
-- évaluation, note ni décision interne n'est retournée (module C), et
-- aucun chemin Storage non plus.
create or replace function public.get_application_detail(
    p_application_id uuid,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $function$
declare
    v_application public.applications%rowtype;
    v_receipt text;
    v_answers jsonb;
    v_documents jsonb;
    v_history jsonb;
    v_audit_result text;
begin
    if (select auth.uid()) is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if p_application_id is null then
        raise exception 'La candidature est obligatoire.';
    end if;

    -- Toute consultation passe par le journal, même lors d'un appel RPC direct.
    v_audit_result := public.record_access_event(
        'viewed',
        p_application_id,
        null,
        case
            when pg_catalog.jsonb_typeof(p_context) = 'object'
             and pg_catalog.octet_length(p_context::text) <= 1000
            then p_context
            else '{}'::jsonb
        end
    );

    -- Un résultat refusé est retourné normalement afin que l'entrée
    -- d'audit ne soit pas annulée par une exception.
    if v_audit_result <> 'recorded'
       or not (select private.can_review_application(p_application_id)) then
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    select a.*
    into v_application
    from public.applications as a
    where a.id = p_application_id;

    if not found then
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    if v_application.status = 'draft' or v_application.submitted_at is null then
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    select r.reference
    into v_receipt
    from public.application_receipts as r
    where r.application_id = p_application_id;

    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'field_key', x.field_key,
                'answer', x.answer
            )
            order by x.field_key
        ),
        '[]'::jsonb
    )
    into v_answers
    from public.application_answers as x
    where x.application_id = p_application_id;

    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'item_no', d.item_no,
                'code', d.code,
                'name', d.name,
                'is_required', d.is_required,
                'document_id', d.document_id,
                'original_filename', d.original_filename,
                'mime_type', d.mime_type,
                'file_size_bytes', d.file_size_bytes,
                'content_check', c.status,
                'previewable',
                    c.status = 'verified'
                    and d.mime_type in (
                        'application/pdf', 'image/jpeg', 'image/png'
                    )
            )
            order by d.item_no
        ),
        '[]'::jsonb
    )
    into v_documents
    from public.get_application_dossier_documents(p_application_id) as d
    left join public.application_document_checks as c
        on c.document_id = d.document_id;

    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'old_status', h.old_status,
                'new_status', h.new_status,
                'changed_at', h.changed_at,
                'public_message', h.public_message,
                'changed_by', h.changed_by
            )
            order by h.changed_at desc, h.id desc
        ),
        '[]'::jsonb
    )
    into v_history
    from (
        select *
        from public.application_status_history
        where application_id = p_application_id
        order by changed_at desc, id desc
        limit 200
    ) as h;

    return pg_catalog.jsonb_build_object(
        'application', pg_catalog.jsonb_build_object(
            'id', v_application.id,
            'offer_id', v_application.offer_id,
            'status', v_application.status,
            'submitted_at', v_application.submitted_at,
            'status_message', v_application.status_message,
            'receipt_reference', v_receipt
        ),
        'candidate', v_application.candidate_snapshot,
        'offer', v_application.offer_snapshot,
        'form_fields', v_application.form_fields_snapshot,
        'answers', v_answers,
        'documents', v_documents,
        'status_history', v_history
    );
end;
$function$;

revoke all on function public.get_application_detail(uuid, jsonb)
    from public, anon, authenticated;

grant execute on function public.get_application_detail(uuid, jsonb)
    to authenticated;


-- ============================================================
-- 3. JOURNALISATION DE LA PRÉVISUALISATION D'UNE PIÈCE
-- ============================================================

-- Remplace la fonction du module I : un événement « document_previewed »
-- s'ajoute aux événements existants (même logique, même retours).
create or replace function public.record_access_event(
    p_event text,
    p_application_id uuid,
    p_document_id uuid default null,
    p_context jsonb default '{}'::jsonb
)
returns text
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_action text;
    v_is_owner boolean;
    v_is_staff boolean;
    v_allowed boolean;
    v_reason text;
    v_context jsonb;
    v_entity_type text;
    v_entity_id uuid;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if p_application_id is null then
        raise exception 'La candidature est obligatoire.';
    end if;

    v_action := case p_event
        when 'viewed' then 'application.viewed'
        when 'document_downloaded' then 'application.document_downloaded'
        when 'document_previewed' then 'application.document_previewed'
        when 'receipt_downloaded' then 'application.receipt_downloaded'
        when 'dossier_downloaded' then 'application.dossier_downloaded'
        else null
    end;

    if v_action is null then
        raise exception 'Type d''événement d''accès inconnu.';
    end if;

    if (p_event in ('document_downloaded', 'document_previewed'))
       <> (p_document_id is not null) then
        raise exception
            'Le document est obligatoire pour un téléchargement ou une prévisualisation de pièce, '
            'et interdit pour les autres événements.';
    end if;

    select exists (
        select 1
        from public.applications as a
        where a.id = p_application_id
          and a.candidate_id = v_actor_id
    )
    into v_is_owner;

    if v_is_owner then
        return 'skipped';
    end if;

    -- Personnel : tout compte possédant un rôle autre que « candidate »,
    -- même désactivé (une tentative d'un compte désactivé doit rester
    -- visible dans le journal).
    select exists (
        select 1
        from public.user_roles as ur
        where ur.user_id = v_actor_id
          and ur.role_code <> 'candidate'
    )
    into v_is_staff;

    if not v_is_staff then
        return 'skipped';
    end if;

    if p_event = 'viewed' then
        -- Une fiche de consultation est réservée au personnel autorisé
        -- et aux dossiers effectivement soumis.
        select exists (
            select 1
            from public.applications as a
            where a.id = p_application_id
              and a.status <> 'draft'
              and a.submitted_at is not null
              and (select private.can_review_application(a.id))
        )
        into v_allowed;
    else
        v_allowed := (select private.can_access_application(p_application_id));
    end if;

    if not v_allowed then
        v_reason := 'no_access';
    elsif p_document_id is not null and not exists (
        select 1
        from public.application_documents as d
        where d.id = p_document_id
          and d.application_id = p_application_id
    ) then
        v_allowed := false;
        v_reason := 'document_mismatch';
    end if;

    v_context := pg_catalog.jsonb_strip_nulls(
        pg_catalog.jsonb_build_object(
            'ip',
            pg_catalog.left(
                nullif(p_context ->> 'ip', ''), 45
            ),
            'user_agent',
            pg_catalog.left(
                nullif(p_context ->> 'user_agent', ''), 200
            )
        )
    );

    if p_document_id is not null then
        v_entity_type := 'application_document';
        v_entity_id := p_document_id;
    else
        v_entity_type := 'application';
        v_entity_id := p_application_id;
    end if;

    insert into public.audit_logs (
        actor_id,
        actor_type,
        action,
        entity_type,
        entity_id,
        outcome,
        metadata,
        context
    )
    values (
        v_actor_id,
        'user',
        v_action,
        v_entity_type,
        v_entity_id,
        case when v_allowed then 'success' else 'denied' end,
        pg_catalog.jsonb_strip_nulls(
            pg_catalog.jsonb_build_object(
                'application_id', p_application_id,
                'reason', v_reason
            )
        ),
        v_context
    );

    return case when v_allowed then 'recorded' else 'denied' end;
end;
$function$;

revoke all on function public.record_access_event(text, uuid, uuid, jsonb)
    from public, anon, authenticated;

grant execute on function public.record_access_event(text, uuid, uuid, jsonb)
    to authenticated;


-- ============================================================
-- 4. EXPORTS : AUTORISATION PUIS JOURNALISATION
-- ============================================================

-- Retour : 'authorized' ou 'denied'. Le refus est RETOURNÉ et non levé :
-- une exception annulerait l'inscription au journal faite dans la même
-- transaction. Seul le dépassement du plafond lève une erreur.
--
-- Plafond provisoire : 10 exports par utilisateur et par fenêtre de
-- 10 minutes (décision D31).
create or replace function public.authorize_application_export(
    p_offer_id uuid
)
returns text
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_is_staff boolean;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if p_offer_id is null or not exists (
        select 1 from public.recruitment_offers as o where o.id = p_offer_id
    ) then
        raise exception 'Offre introuvable.';
    end if;

    if not (select private.has_permission('applications.export')) then
        select exists (
            select 1
            from public.user_roles as ur
            where ur.user_id = v_actor_id
              and ur.role_code <> 'candidate'
        )
        into v_is_staff;

        -- Seules les tentatives du personnel sont inscrites : un compte
        -- sans rôle ne peut pas remplir le journal.
        if v_is_staff then
            insert into public.audit_logs (
                actor_id, actor_type, action, entity_type, entity_id,
                outcome, metadata
            )
            values (
                v_actor_id, 'user', 'applications.exported',
                'recruitment_offer', p_offer_id, 'denied',
                '{"reason":"no_permission"}'::jsonb
            );
        end if;

        return 'denied';
    end if;

    if (
        select pg_catalog.count(*)
        from public.audit_logs as l
        where l.actor_id = v_actor_id
          and l.action = 'applications.exported'
          and l.outcome = 'success'
          and l.created_at > pg_catalog.now() - interval '10 minutes'
    ) >= 10 then
        raise exception
            'Trop d''exports récents : réessayez dans quelques minutes.';
    end if;

    return 'authorized';
end;
$function$;

revoke all on function public.authorize_application_export(uuid)
    from public, anon, authenticated;

grant execute on function public.authorize_application_export(uuid)
    to authenticated;


-- À appeler AVANT de livrer le fichier. Le nombre de lignes et les
-- critères sont fournis par le serveur d'application : indicatifs ;
-- l'acteur, l'offre, le format et la date ne sont pas falsifiables.
create or replace function public.record_application_export(
    p_offer_id uuid,
    p_format text,
    p_row_count integer,
    p_criteria jsonb default '{}'::jsonb,
    p_context jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_now timestamptz;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (select private.has_permission('applications.export')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à exporter des candidatures.';
    end if;

    if p_offer_id is null or not exists (
        select 1 from public.recruitment_offers as o where o.id = p_offer_id
    ) then
        raise exception 'Offre introuvable.';
    end if;

    if p_format is null or p_format not in ('xlsx', 'pdf') then
        raise exception 'Format d''export invalide.';
    end if;

    if p_row_count is null or p_row_count < 0 or p_row_count > 100000 then
        raise exception 'Nombre de lignes invalide.';
    end if;

    -- Un seul export final peut contrôler le plafond à la fois pour
    -- un utilisateur donné.
    perform pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            'applications.export:' || v_actor_id::text,
            0
        )
    );

    v_now := pg_catalog.clock_timestamp();

    -- Le contrôle final est effectué dans la même transaction
    -- que l'inscription au journal.
    if (
        select pg_catalog.count(*)
        from public.audit_logs as l
        where l.actor_id = v_actor_id
          and l.action = 'applications.exported'
          and l.outcome = 'success'
          and l.created_at > v_now - interval '10 minutes'
    ) >= 10 then
        raise exception
            'Trop d''exports récents : réessayez dans quelques minutes.';
    end if;

    insert into public.audit_logs (
        actor_id, actor_type, action, entity_type, entity_id,
        outcome, metadata, context, created_at
    )
    values (
        v_actor_id,
        'user',
        'applications.exported',
        'recruitment_offer',
        p_offer_id,
        'success',
        pg_catalog.jsonb_build_object(
            'format', p_format,
            'row_count', p_row_count,
            'criteria',
                case
                    when pg_catalog.jsonb_typeof(p_criteria) = 'object'
                     and pg_catalog.octet_length(p_criteria::text) <= 1000
                    then p_criteria
                    else '{}'::jsonb
                end
        ),
        pg_catalog.jsonb_strip_nulls(
            pg_catalog.jsonb_build_object(
                'ip',
                pg_catalog.left(nullif(p_context ->> 'ip', ''), 45),
                'user_agent',
                pg_catalog.left(nullif(p_context ->> 'user_agent', ''), 200)
            )
        ),
        v_now
    );
end;
$function$;

revoke all on function public.record_application_export(
    uuid, text, integer, jsonb, jsonb
) from public, anon, authenticated;

grant execute on function public.record_application_export(
    uuid, text, integer, jsonb, jsonb
) to authenticated;
