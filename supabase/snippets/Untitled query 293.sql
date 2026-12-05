SELECT
    j.channel,
    j.status,
    j.attempt_count,
    j.retryable,
    j.provider,
    j.sent_at,
    a.attempt_number,
    a.result,
    a.error_code,
    a.attempted_at
FROM public.notification_jobs j
LEFT JOIN public.notification_attempts a
    ON a.notification_id = j.id
WHERE j.application_id =
    '2675f223-d0af-4be8-9f05-0c2314f55f23'
ORDER BY a.attempt_number;