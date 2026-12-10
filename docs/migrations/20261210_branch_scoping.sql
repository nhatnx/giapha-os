-- ==========================================
-- PHẠM VI NHÁNH: XEM THEO HUYẾT THỐNG + GIỚI HẠN QUYỀN GHI CỦA EDITOR
--
-- 1. Định nghĩa lại "nhánh" của tài khoản đã liên kết person:
--    = mọi người có huyết thống với person đó (chung tổ tiên: anh chị em,
--      cô dì chú bác, anh chị em họ, cháu, ...) + vợ/chồng của họ (1 bậc).
--    Bản trước (20260706) chỉ lấy tổ tiên trực hệ + hậu duệ của chính person,
--    nên không thấy anh chị em, chú bác, anh chị em họ.
--    Vợ/chồng chỉ hiển thị bản thân họ — không lan sang cha mẹ, anh chị em
--    hay con riêng của vợ/chồng (không cùng huyết thống).
--    Con dâu/con rể (persons.is_in_law = true) thấy GỘP cả nhánh huyết thống của
--    chính mình lẫn nhánh của vợ/chồng.
--
-- 2. persons.created_by: person do editor tạo luôn thuộc phạm vi của editor đó
--    (trước đây editor tạo person mới bị RLS chặn ở bước RETURNING vì person
--    chưa có quan hệ nên nằm ngoài nhánh).
--
-- 3. Quyền GHI của editor (persons, relationships) giới hạn trong phạm vi của mình;
--    quan hệ chỉ được thêm/sửa/xoá khi cả hai đầu thuộc phạm vi — tránh nối
--    person ngoài nhánh vào để tự mở rộng phạm vi xem.
--
-- Đồng thời đồng bộ policy SELECT của relationships với docs/schema.sql.
-- ==========================================

-- 1. Cột người tạo person (person tạo trước migration này có created_by = NULL)
ALTER TABLE public.persons
  ADD COLUMN IF NOT EXISTS created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid();
CREATE INDEX IF NOT EXISTS idx_persons_created_by ON public.persons(created_by);

-- 2. Hàm tính nhánh huyết thống (giữ nguyên chữ ký)
CREATE OR REPLACE FUNCTION public.get_visible_person_ids(root_person_id uuid)
RETURNS TABLE(person_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  -- Gốc tính huyết thống: chính người đó, và nếu là con dâu/con rể thì thêm vợ/chồng
  WITH RECURSIVE roots AS (
    SELECT root_person_id AS id
    UNION
    SELECT CASE WHEN r.person_a = root_person_id THEN r.person_b ELSE r.person_a END
    FROM public.relationships r
    JOIN public.persons p ON p.id = root_person_id AND p.is_in_law
    WHERE r.type = 'marriage' AND root_person_id IN (r.person_a, r.person_b)
  ),
  ancestors AS (
    SELECT id FROM roots
    UNION
    SELECT r.person_a FROM ancestors a
    JOIN public.relationships r ON r.person_b = a.id AND r.type IN ('biological_child','adopted_child')
  ),
  blood AS (
    SELECT id FROM ancestors
    UNION
    SELECT r.person_b FROM blood b
    JOIN public.relationships r ON r.person_a = b.id AND r.type IN ('biological_child','adopted_child')
  ),
  with_spouses AS (
    SELECT id FROM blood
    UNION SELECT r.person_b FROM blood b JOIN public.relationships r ON r.person_a = b.id AND r.type = 'marriage'
    UNION SELECT r.person_a FROM blood b JOIN public.relationships r ON r.person_b = b.id AND r.type = 'marriage'
  )
  SELECT id FROM with_spouses;
$$;
REVOKE ALL ON FUNCTION public.get_visible_person_ids(uuid) FROM PUBLIC;

-- 3. Phạm vi của caller = nhánh của person đã liên kết + person do chính mình tạo
CREATE OR REPLACE FUNCTION public.get_my_visible_person_ids()
RETURNS TABLE(person_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT v.person_id
  FROM public.get_visible_person_ids(public.current_person_id()) v
  WHERE v.person_id IS NOT NULL
  UNION
  SELECT p.id FROM public.persons p
  WHERE auth.uid() IS NOT NULL AND p.created_by = auth.uid();
$$;
REVOKE ALL ON FUNCTION public.get_my_visible_person_ids() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_my_visible_person_ids() TO authenticated;

-- can_view_person dùng chung định nghĩa phạm vi ở trên
CREATE OR REPLACE FUNCTION public.can_view_person(target_person_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT public.is_admin()
    OR EXISTS (SELECT 1 FROM public.get_my_visible_person_ids() v WHERE v.person_id = target_person_id);
$$;
REVOKE ALL ON FUNCTION public.can_view_person(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_view_person(uuid) TO authenticated;

-- 4. Policy SELECT relationships: chỉ hiển thị khi CẢ HAI đầu đều hiển thị
DROP POLICY IF EXISTS "Scoped read access for authenticated users" ON public.relationships;
CREATE POLICY "Scoped read access for authenticated users" ON public.relationships
FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR (
    person_a IN (SELECT person_id FROM public.get_my_visible_person_ids())
    AND person_b IN (SELECT person_id FROM public.get_my_visible_person_ids())
  )
);

-- 5. Policy SELECT persons: thêm `created_by = auth.uid()` kiểm tra trực tiếp trên dòng —
-- hàm STABLE get_my_visible_person_ids() không thấy dòng vừa INSERT trong cùng câu lệnh,
-- nên INSERT ... RETURNING của editor sẽ bị chặn nếu chỉ dựa vào hàm.
DROP POLICY IF EXISTS "Scoped read access for authenticated users" ON public.persons;
CREATE POLICY "Scoped read access for authenticated users" ON public.persons
FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR created_by = auth.uid()
  OR id IN (SELECT person_id FROM public.get_my_visible_person_ids())
);

-- 6. Quyền ghi persons: editor chỉ trong phạm vi của mình
DROP POLICY IF EXISTS "Admins and Editors can insert persons" ON public.persons;
DROP POLICY IF EXISTS "Admins and Editors can update persons" ON public.persons;
DROP POLICY IF EXISTS "Admins and Editors can delete persons" ON public.persons;
CREATE POLICY "Admins and Editors can insert persons" ON public.persons FOR INSERT TO authenticated
WITH CHECK (public.is_admin() OR (public.is_editor() AND created_by = auth.uid()));
CREATE POLICY "Admins and Editors can update persons" ON public.persons FOR UPDATE TO authenticated
USING (public.is_admin() OR (public.is_editor() AND (created_by = auth.uid() OR id IN (SELECT person_id FROM public.get_my_visible_person_ids()))))
WITH CHECK (public.is_admin() OR (public.is_editor() AND (created_by = auth.uid() OR id IN (SELECT person_id FROM public.get_my_visible_person_ids()))));
CREATE POLICY "Admins and Editors can delete persons" ON public.persons FOR DELETE TO authenticated
USING (public.is_admin() OR (public.is_editor() AND (created_by = auth.uid() OR id IN (SELECT person_id FROM public.get_my_visible_person_ids()))));

-- 7. Quyền ghi relationships: editor chỉ khi cả hai đầu thuộc phạm vi của mình
DROP POLICY IF EXISTS "Admins and Editors can insert relationships" ON public.relationships;
DROP POLICY IF EXISTS "Admins and Editors can update relationships" ON public.relationships;
DROP POLICY IF EXISTS "Admins and Editors can delete relationships" ON public.relationships;
CREATE POLICY "Admins and Editors can insert relationships" ON public.relationships FOR INSERT TO authenticated
WITH CHECK (
  public.is_admin()
  OR (
    public.is_editor()
    AND person_a IN (SELECT person_id FROM public.get_my_visible_person_ids())
    AND person_b IN (SELECT person_id FROM public.get_my_visible_person_ids())
  )
);
CREATE POLICY "Admins and Editors can update relationships" ON public.relationships FOR UPDATE TO authenticated
USING (
  public.is_admin()
  OR (
    public.is_editor()
    AND person_a IN (SELECT person_id FROM public.get_my_visible_person_ids())
    AND person_b IN (SELECT person_id FROM public.get_my_visible_person_ids())
  )
)
WITH CHECK (
  public.is_admin()
  OR (
    public.is_editor()
    AND person_a IN (SELECT person_id FROM public.get_my_visible_person_ids())
    AND person_b IN (SELECT person_id FROM public.get_my_visible_person_ids())
  )
);
CREATE POLICY "Admins and Editors can delete relationships" ON public.relationships FOR DELETE TO authenticated
USING (
  public.is_admin()
  OR (
    public.is_editor()
    AND person_a IN (SELECT person_id FROM public.get_my_visible_person_ids())
    AND person_b IN (SELECT person_id FROM public.get_my_visible_person_ids())
  )
);
