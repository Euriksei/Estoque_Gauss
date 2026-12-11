"use client";
import { useState } from "react";
import { FiltroResponsavel } from "@/components/FiltroResponsavel";

// Filtros do Histórico (GET na própria URL: o filtro roda no servidor). No celular ficam atrás do botão "Filtros".
export function FiltrosHistorico({ periodo, de, ate, q, tipo, usuario, situacao = "", resp = "", responsaveis = [], tipos, usuarios }: {
  periodo: string; de: string; ate: string; q: string; tipo: string; usuario: string; situacao?: string;
  resp?: string; responsaveis?: { id: string; nome: string }[];
  tipos: [string, string][]; usuarios: { id: string; nome: string }[];
}) {
  const [aberto, setAberto] = useState(false);
  const [per, setPer] = useState(periodo);
  const atalhos: [string, string][] = [["hoje", "Hoje"], ["7d", "7 dias"], ["30d", "30 dias"], ["mes", "Este mês"], ["custom", "Personalizado"]];
  return (
    <div className="py-1">
      <button type="button" className="btn-sec md:hidden" onClick={() => setAberto(!aberto)}>{aberto ? "Fechar filtros" : "Filtros"}</button>
      <form className={`${aberto ? "flex" : "hidden"} mt-2 flex-wrap items-end gap-2 md:mt-0 md:flex`}>
        <div className="flex flex-wrap gap-1" role="group" aria-label="Período">
          {atalhos.map(([v, n]) => (
            <button key={v} type="button"
              onClick={(e) => {
                setPer(v);
                if (v === "custom") return;
                // Atalho: aplica na hora (um só campo "periodo" no GET).
                const f = e.currentTarget.form!;
                (f.elements.namedItem("periodo") as HTMLInputElement).value = v;
                f.requestSubmit();
              }}
              className={`rounded-full border px-3 py-1 text-xs font-medium ${per === v ? "border-marinho-700 bg-marinho-700 text-white" : "border-slate-300 bg-white text-slate-700"}`}>{n}</button>
          ))}
        </div>
        {per === "custom" && (
          <>
            <label className="text-xs">De<input type="date" name="de" defaultValue={de} className="campo mt-0.5 w-auto" /></label>
            <label className="text-xs">Até<input type="date" name="ate" defaultValue={ate} className="campo mt-0.5 w-auto" /></label>
          </>
        )}
        <input type="hidden" name="periodo" value={per} />
        <input name="q" defaultValue={q} placeholder="Item, cliente, HW ou nº da solicitação" className="campo w-64" />
        <select name="tipo" defaultValue={tipo} className="campo w-auto">
          <option value="">Todos os tipos</option>
          {tipos.map(([v, n]) => <option key={v} value={v}>{n}</option>)}
        </select>
        {usuarios.length > 1 && (
          <select name="usuario" defaultValue={usuario} className="campo w-auto">
            <option value="">Todos os usuários</option>
            {usuarios.map((u) => <option key={u.id} value={u.id}>{u.nome}</option>)}
          </select>
        )}
        <select name="situacao" defaultValue={situacao} className="campo w-auto" aria-label="Situação da solicitação">
          <option value="">Todas as situações</option>
          <option value="em_transporte">Em transporte</option>
          <option value="encerrada_parcial">Encerrada parcialmente</option>
        </select>
        <FiltroResponsavel valor={resp} opcoes={responsaveis} />
        <button className="btn-sec">Filtrar</button>
      </form>
    </div>
  );
}
