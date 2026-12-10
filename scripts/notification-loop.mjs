// Déclenchement périodique LOCAL du worker de notifications (développement
// et démonstration). Ne remplace pas un ordonnanceur en production.
//
//   npm run worker:loop
//
// Variables lues dans l'environnement (ex. via `node --env-file=.env.local`) :
//   NOTIFICATION_WORKER_SECRET  secret du worker (32 caractères minimum)
//   NOTIFICATION_WORKER_URL     défaut : http://localhost:3000/api/internal/notifications/dispatch
//   NOTIFICATION_LOOP_SECONDS   défaut : 30 (minimum 5)

const secret = process.env.NOTIFICATION_WORKER_SECRET;
const url =
  process.env.NOTIFICATION_WORKER_URL ??
  "http://localhost:3000/api/internal/notifications/dispatch";
const seconds = Math.max(5, Number(process.env.NOTIFICATION_LOOP_SECONDS ?? "30") || 30);

if (!secret || secret.length < 32) {
  console.error("NOTIFICATION_WORKER_SECRET manquant ou trop court (32 caractères minimum).");
  process.exit(1);
}

let stopped = false;
process.on("SIGINT", () => {
  stopped = true;
});

async function tick() {
  try {
    const response = await fetch(url, {
      method: "POST",
      headers: { Authorization: `Bearer ${secret}` },
    });
    const body = await response.json().catch(() => ({}));
    console.log(new Date().toISOString(), response.status, JSON.stringify(body.summary ?? body));
  } catch (error) {
    console.error(new Date().toISOString(), "échec :", error instanceof Error ? error.message : error);
  }
}

console.log(`Worker de notifications : un appel toutes les ${seconds} s (Ctrl+C pour arrêter).`);

while (!stopped) {
  await tick();
  await new Promise((resolve) => setTimeout(resolve, seconds * 1000));
}
