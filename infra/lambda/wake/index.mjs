// Reveil de l'instance Apex, appele par la page /_apex/wake.html via CloudFront (GET /_apex/wake).
// Demarre l'instance si elle est arretee et renvoie son etat. Ne fait rien d'autre : pas de
// parametre, une seule instance (INSTANCE_ID), droits IAM limites a son demarrage.
import { EC2Client, DescribeInstancesCommand, StartInstancesCommand } from "@aws-sdk/client-ec2";

const ec2 = new EC2Client({});
const INSTANCE_ID = process.env.INSTANCE_ID;

const json = (statusCode, body) => ({
  statusCode,
  headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  body: JSON.stringify(body),
});

export const handler = async (event) => {
  if (event?.requestContext?.http?.method !== "GET") return json(405, { error: "GET uniquement" });

  try {
    const out = await ec2.send(new DescribeInstancesCommand({ InstanceIds: [INSTANCE_ID] }));
    const state = out.Reservations?.[0]?.Instances?.[0]?.State?.Name ?? "unknown";

    if (state === "stopped") {
      await ec2.send(new StartInstancesCommand({ InstanceIds: [INSTANCE_ID] }));
      console.log(JSON.stringify({ action: "start", instance: INSTANCE_ID }));
      return json(202, { state: "pending" });
    }
    // "stopping" : la page rappellera dans quelques secondes et demarrera l'instance ensuite.
    return json(200, { state });
  } catch (err) {
    console.error(JSON.stringify({ error: err?.name ?? "Error", message: err?.message }));
    return json(500, { error: "Reveil impossible pour le moment." });
  }
};
