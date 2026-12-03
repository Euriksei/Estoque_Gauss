import { createServerClient } from "@supabase/ssr";
import { NextResponse, type NextRequest } from "next/server";

// Renova a sessão e manda quem não está logado para /login.
export async function middleware(req: NextRequest) {
  let res = NextResponse.next({ request: req });
  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
    {
      cookies: {
        getAll: () => req.cookies.getAll(),
        setAll: (list) => {
          list.forEach(({ name, value }) => req.cookies.set(name, value));
          res = NextResponse.next({ request: req });
          list.forEach(({ name, value, options }) => res.cookies.set(name, value, options));
        },
      },
    },
  );
  // getClaims: confere o JWT localmente (chaves assimétricas) e só vai à rede quando precisa renovar a sessão
  // ou quando o projeto ainda usa o segredo legado (aí faz o mesmo que o getUser). As páginas validam o usuário de novo.
  const { data } = await supabase.auth.getClaims();
  const livre = ["/login", "/auth/confirm"].some((p) => req.nextUrl.pathname.startsWith(p));
  if (!data?.claims?.sub && !livre) {
    const url = req.nextUrl.clone();
    url.pathname = "/login";
    return NextResponse.redirect(url);
  }
  return res;
}

export const config = { matcher: ["/((?!_next/static|_next/image|favicon.ico|icon.png|apple-icon.png|.*\.(?:png|jpg|jpeg|svg|ico|webp)$).*)"] };
