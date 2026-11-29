import { createBrowserClient } from "@supabase/ssr";

export function supabaseBrowser() {
  return createBrowserClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
  );
}

// Chama uma função do banco sem deixar a tela quebrar: erro de rede ou do banco volta como mensagem.
export async function rpcSeguro<T = unknown>(fn: string, args?: Record<string, unknown>): Promise<{ data: T | null; error: { message: string } | null }> {
  try {
    const { data, error } = await supabaseBrowser().rpc(fn, args);
    if (error) return { data: null, error: { message: /failed to fetch|network|load failed/i.test(error.message) ? "Sem conexão com o servidor. Confira a internet e tente de novo." : error.message } };
    return { data: data as T, error: null };
  } catch {
    return { data: null, error: { message: "Sem conexão com o servidor. Confira a internet e tente de novo." } };
  }
}
