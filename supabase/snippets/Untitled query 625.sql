SELECT table_name
FROM information_schema.tables
WHERE table_schema = 'public'
AND table_name IN (
    'recruitment_offers',
    'offer_documents',
    'offer_required_documents',
    'offer_form_fields'
)
ORDER BY table_name;