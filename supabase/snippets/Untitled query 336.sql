SELECT
    id,
    application_id,
    channel,
    status,
    recipient_address,
    template_key,
    attempt_count,
    next_attempt_at
FROM public.notification_jobs
WHERE application_id = '2675f223-d0af-4be8-9f05-0c2314f55f23';