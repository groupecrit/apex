import { NextResponse } from "next/server";
import { prisma } from "@/lib/prisma";

// Sonde de sante, sans session : utilisee par le script de deploiement et par la page
// "Apex demarre..." (reveil de l'instance) pour savoir quand l'application repond.
// Elle ne renvoie aucune donnee : seulement si la base de donnees est joignable.
export const dynamic = "force-dynamic";

export async function GET() {
  try {
    await prisma.$queryRaw`SELECT 1`;
    return NextResponse.json({ ok: true }, { headers: { "Cache-Control": "no-store" } });
  } catch {
    return NextResponse.json({ ok: false }, { status: 503, headers: { "Cache-Control": "no-store" } });
  }
}
