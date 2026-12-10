"use client";

import { useUser } from "@/components/UserProvider";
import { Search, X } from "lucide-react";
import { useEffect, useState } from "react";

export interface PersonOption {
  id: string;
  full_name: string;
  birth_year: number | null;
  generation: number | null;
}

interface PersonSearchSelectProps {
  selected: PersonOption | null;
  onSelect: (person: PersonOption | null) => void;
  // Person đã liên kết tài khoản khác — ẩn khỏi kết quả tìm kiếm
  excludePersonIds?: string[];
}

// Ô tìm kiếm & chọn 1 thành viên trong cây (dùng cho gán tài khoản ↔ thành viên)
export default function PersonSearchSelect({
  selected,
  onSelect,
  excludePersonIds = [],
}: Readonly<PersonSearchSelectProps>) {
  const { supabase } = useUser();
  const [searchTerm, setSearchTerm] = useState("");
  // Kết quả gắn với từ khoá đã tìm — trạng thái "đang tìm" được suy ra khi render
  // (từ khoá hiện tại chưa có kết quả) thay vì setState trong effect
  const [result, setResult] = useState<{
    term: string;
    items: PersonOption[];
  }>({ term: "", items: [] });

  const term = searchTerm.trim();
  // Chuỗi ổn định để dùng làm dependency (mảng prop đổi identity mỗi render)
  const excludeKey = excludePersonIds.join(",");

  useEffect(() => {
    if (term.length < 2) return;

    let cancelled = false;
    const timeoutId = setTimeout(async () => {
      let items: PersonOption[] = [];
      try {
        let query = supabase
          .from("persons")
          .select("id, full_name, birth_year, generation")
          .ilike("full_name", `%${term}%`);
        // Loại trừ ngay trong truy vấn để person đã liên kết không chiếm chỗ trong 8 kết quả
        if (excludeKey) {
          query = query.not("id", "in", `(${excludeKey})`);
        }
        const { data, error } = await query.limit(8);
        if (!error) items = (data as PersonOption[]) ?? [];
      } catch (err) {
        console.error("Failed to search persons:", err);
      }
      if (!cancelled) setResult({ term, items });
    }, 300);

    return () => {
      cancelled = true;
      clearTimeout(timeoutId);
    };
  }, [term, supabase, excludeKey]);

  const isSearching = term.length >= 2 && result.term !== term;
  const results = result.term === term ? result.items : [];

  if (selected) {
    return (
      <div className="flex items-center justify-between gap-2 px-3 py-2 bg-amber-50/80 border border-amber-200/60 rounded-lg">
        <span className="text-sm font-medium text-stone-800 truncate">
          {selected.full_name}
          {selected.generation != null && (
            <span className="ml-2 text-xs font-normal text-stone-500">
              Đời thứ {selected.generation}
            </span>
          )}
        </span>
        <button
          type="button"
          onClick={() => onSelect(null)}
          className="text-stone-400 hover:text-red-600 transition-colors shrink-0"
          title="Bỏ chọn thành viên"
        >
          <X className="size-4" />
        </button>
      </div>
    );
  }

  const visibleResults = results.filter(
    (p) => !excludePersonIds.includes(p.id),
  );

  return (
    <div className="relative">
      <div className="relative">
        <Search className="absolute left-3 top-1/2 -translate-y-1/2 size-4 text-stone-400 pointer-events-none" />
        <input
          type="text"
          value={searchTerm}
          onChange={(e) => setSearchTerm(e.target.value)}
          className="w-full pl-9 pr-3 py-2 sm:py-2.5 bg-white text-stone-900 placeholder-stone-400 border border-stone-300 rounded-lg shadow-sm focus:outline-none focus:ring-1 focus:ring-amber-500 focus:border-amber-500 transition-colors"
          placeholder="Tìm thành viên theo tên..."
        />
      </div>

      {term.length >= 2 && (
        <div className="absolute z-10 mt-1 w-full bg-white border border-stone-200 rounded-lg shadow-lg max-h-56 overflow-y-auto">
          {isSearching ? (
            <p className="px-3 py-2.5 text-sm text-stone-500">Đang tìm...</p>
          ) : visibleResults.length > 0 ? (
            visibleResults.map((p) => (
              <button
                key={p.id}
                type="button"
                onClick={() => {
                  onSelect(p);
                  setSearchTerm("");
                }}
                className="w-full text-left px-3 py-2.5 text-sm hover:bg-amber-50 transition-colors flex items-center justify-between gap-2"
              >
                <span className="font-medium text-stone-800 truncate">
                  {p.full_name}
                </span>
                <span className="text-xs text-stone-500 shrink-0">
                  {[
                    p.generation != null ? `Đời ${p.generation}` : null,
                    p.birth_year ? `Sinh ${p.birth_year}` : null,
                  ]
                    .filter(Boolean)
                    .join(" · ")}
                </span>
              </button>
            ))
          ) : (
            <p className="px-3 py-2.5 text-sm text-stone-500">
              Không tìm thấy thành viên phù hợp (thành viên đã liên kết tài
              khoản sẽ không hiển thị).
            </p>
          )}
        </div>
      )}
    </div>
  );
}
