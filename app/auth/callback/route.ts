
import { NextResponse, type NextRequest } from "next/server";
import { createClient } from "@/lib/supabase/server";

const DEFAULT_NEXT_PATH = "/verification-telephone";

function getSafeNextPath(
  value: string | null,
  origin: string
): string {
  if (
    !value ||
    !value.startsWith("/") ||
    value.startsWith("//") ||
    value.includes("\\")
  ) {
    return DEFAULT_NEXT_PATH;
  }

  const target = new URL(value, origin);

  if (target.origin !== origin) {
    return DEFAULT_NEXT_PATH;
  }

  return `${target.pathname}${target.search}${target.hash}`;
}

export async function GET(request: NextRequest) {
  const { searchParams, origin } = new URL(request.url);

  const code = searchParams.get("code");
  const nextPath = getSafeNextPath(
    searchParams.get("next"),
    origin
  );

  const authError =
    searchParams.get("error") ||
    searchParams.get("error_description");

  if (authError || !code) {
    return NextResponse.redirect(
      new URL("/connexion?error=confirmation", origin)
    );
  }

  const supabase = await createClient();

  const { error } =
    await supabase.auth.exchangeCodeForSession(code);

  if (error) {
    return NextResponse.redirect(
      new URL("/connexion?error=confirmation", origin)
    );
  }

  return NextResponse.redirect(
    new URL(nextPath, origin)
  );
}
