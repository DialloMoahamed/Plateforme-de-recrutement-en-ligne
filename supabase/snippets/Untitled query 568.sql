SELECT
    id,
    email,
    first_name,
    last_name,
    email_verified_at,
    phone,
    phone_verified_at
FROM public.profiles
WHERE email = 'ADRESSE_DU_COMPTE_DE_TEST';