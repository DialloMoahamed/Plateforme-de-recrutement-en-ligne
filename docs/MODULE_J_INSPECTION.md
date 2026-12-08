# Module J — inspection serveur des pièces de candidature

## Route ajoutée

`POST /api/applications/{applicationId}/documents/{documentId}/verify`

La route ne reçoit pas les octets du fichier et ne fait pas confiance à un résultat transmis par le navigateur. Elle exige une session, vérifie que la ligne `application_documents` est lisible sous les politiques RLS, puis vérifie que l'appelant est bien le candidat propriétaire et que le dossier est encore en brouillon.

Le serveur récupère ensuite les métadonnées par la fonction `get_document_storage_info` réservée à `service_role`, télécharge l'objet du bucket privé `candidate-applications`, inspecte ses octets, calcule SHA-256 et enregistre le résultat via `record_document_verification`.

## Contrôles structurels

- La taille réelle est limitée au plus petit de la limite de la pièce, 10 Mio et de la taille constatée dans Storage.
- L'extension, le MIME déclaré et la signature réelle doivent correspondre pour PDF, JPEG et PNG.
- PDF : en-tête, marqueur EOF, analyse de structure via `pdf-lib`, rejet conservateur de tokens PDF actifs (JavaScript, OpenAction, Launch, fichiers embarqués, etc.).
- JPEG : marqueurs SOI/EOI, segments, dimensions et analyseur d'image `pdf-lib`.
- PNG : ordre des chunks, CRC, IHDR, IDAT/IEND, dimensions et analyseur d'image `pdf-lib`.
- Les images dépassant 20 mégapixels sont rejetées pour limiter les décompressions excessives.
- SHA-256 est calculé sur les octets téléchargés côté serveur.

## Appel après dépôt

Le parcours doit créer l'objet Storage et sa ligne `application_documents` avant d'appeler la route de vérification. L'appel doit être effectué avec la session du candidat :

```ts
await fetch(
  `/api/applications/${applicationId}/documents/${documentId}/verify`,
  { method: "POST" },
);
```

La réponse `200` signifie que la vérification structurelle est enregistrée. La réponse `422` signifie que le document a été rejeté. Une modification de l'objet après l'inspection est détectée par la comparaison de son identifiant Storage et de son ETag lors de l'enregistrement, puis par le trigger de soumission.

## Limite explicite

Ce contrôle n'est pas un antivirus et ne détecte pas toutes les charges malveillantes possibles. Il n'effectue pas d'OCR, ne vérifie pas l'authenticité d'un diplôme et ne désinfecte pas les fichiers. L'analyse anti-malware nécessite encore le fournisseur à valider (décision D23).

## Vérifications à exécuter dans le dépôt

```bash
npm run lint
npm run build
```

Tests fonctionnels à réaliser sur l'environnement Supabase local : PDF valide, PDF corrompu, PDF avec action JavaScript, faux PDF renommé, JPEG valide/corrompu, PNG avec CRC incorrect, taille excessive, remplacement de l'objet après vérification, tentative depuis un autre compte et soumission sans vérification.

La route vérifie une pièce déjà enregistrée. Elle ne remplace pas le futur endpoint ou composant d'upload : le flux d'upload doit appeler cette route après la création de la ligne `application_documents`.
