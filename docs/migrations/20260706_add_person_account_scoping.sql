-- ==========================================
-- PERSON-SCOPED ACCOUNT ASSIGNMENT
-- Liên kết tài khoản (profiles) với thành viên (persons) và giới hạn
-- phạm vi XEM cây gia phả theo tài khoản (tổ tiên + hậu duệ + vợ/chồng).
-- Quyền GHI của editor giữ nguyên (không giới hạn theo nhánh).
-- Tài khoản chưa liên kết person nào sẽ thấy cây rỗng (không fallback).
-- ==========================================

-- 1. Cột liên kết trên profiles
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS person_id UUID REFERENCES public.persons(id) ON DELETE SET NULL;

-- Mỗi person chỉ được liên kết với tối đa 1 tài khoản (NULL không giới hạn)
CREATE UNIQUE INDEX IF NOT EXISTS idx_profiles_person_id_unique
  ON public.profiles(person_id) WHERE person_id IS NOT NULL;

-- 2. Hàm tính tập person hiển thị cho 1 gốc: toàn bộ tổ tiên + toàn bộ hậu duệ
-- + vợ/chồng của từng người trong chuỗi đó (1 bậc).
-- Quy ước quan hệ cha/mẹ-con: person_a = cha/mẹ, person_b = con.
-- Chỉ dùng nội bộ (được gọi từ các hàm SECURITY DEFINER khác) — không grant cho authenticated
-- vì nếu gọi trực tiếp qua PostgREST sẽ lộ cấu trúc cây từ UUID bất kỳ.
CREATE OR REPLACE FUNCTION public.get_visible_person_ids(root_person_id uuid)
RETURNS TABLE(person_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  WITH RECURSIVE ancestors AS (
    SELECT root_person_id AS id
    UNION
    SELECT r.person_a FROM ancestors a
    JOIN public.relationships r ON r.person_b = a.id AND r.type IN ('biological_child','adopted_child')
  ),
  descendants AS (
    SELECT root_person_id AS id
    UNION
    SELECT r.person_b FROM descendants d
    JOIN public.relationships r ON r.person_a = d.id AND r.type IN ('biological_child','adopted_child')
  ),
  core AS (SELECT id FROM ancestors UNION SELECT id FROM descendants),
  with_spouses AS (
    SELECT id FROM core
    UNION SELECT r.person_b FROM core c JOIN public.relationships r ON r.person_a = c.id AND r.type = 'marriage'
    UNION SELECT r.person_a FROM core c JOIN public.relationships r ON r.person_b = c.id AND r.type = 'marriage'
  )
  SELECT id FROM with_spouses;
$$;
REVOKE ALL ON FUNCTION public.get_visible_person_ids(uuid) FROM PUBLIC;

-- 3. Helper: person_id đang liên kết với tài khoản hiện tại (NULL nếu chưa liên kết)
CREATE OR REPLACE FUNCTION public.current_person_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT person_id FROM public.profiles WHERE id = auth.uid(); $$;
REVOKE ALL ON FUNCTION public.current_person_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.current_person_id() TO authenticated;

-- 4. Tập person hiển thị của CHÍNH tài khoản hiện tại — dùng trong RLS policy.
-- (Policy chạy với quyền của người truy vấn nên hàm này phải grant cho authenticated;
-- nó chỉ trả về tập của chính caller nên không lộ thêm dữ liệu.)
CREATE OR REPLACE FUNCTION public.get_my_visible_person_ids()
RETURNS TABLE(person_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT v.person_id
  FROM public.get_visible_person_ids(public.current_person_id()) v
  WHERE v.person_id IS NOT NULL;
$$;
REVOKE ALL ON FUNCTION public.get_my_visible_person_ids() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_my_visible_person_ids() TO authenticated;

-- 5. Kiểm tra 1 person có nằm trong tập hiển thị của caller không
-- (dùng cho kiểm tra đơn lẻ trong các RPC bên dưới)
CREATE OR REPLACE FUNCTION public.can_view_person(target_person_id uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
DECLARE cid uuid;
BEGIN
  IF public.is_admin() THEN RETURN true; END IF;
  cid := public.current_person_id();
  IF cid IS NULL THEN RETURN false; END IF;
  RETURN EXISTS (SELECT 1 FROM public.get_visible_person_ids(cid) v WHERE v.person_id = target_person_id);
END; $$;
REVOKE ALL ON FUNCTION public.can_view_person(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_view_person(uuid) TO authenticated;

-- 6. Thay policy SELECT USING (true) bằng policy giới hạn theo tập hiển thị
DROP POLICY IF EXISTS "Enable read access for authenticated users" ON public.persons;
DROP POLICY IF EXISTS "Scoped read access for authenticated users" ON public.persons;
CREATE POLICY "Scoped read access for authenticated users" ON public.persons
FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR id IN (SELECT person_id FROM public.get_my_visible_person_ids())
);

-- Quan hệ chỉ hiển thị khi CẢ HAI đầu đều hiển thị (tránh lộ UUID của person bị ẩn)
DROP POLICY IF EXISTS "Enable read access for authenticated users" ON public.relationships;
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

-- 7. RPC: xem tài khoản đang liên kết với 1 person
DROP TYPE IF EXISTS public.person_account_data CASCADE;
CREATE TYPE public.person_account_data AS (
    user_id uuid,
    email text,
    role public.user_role_enum,
    is_active boolean
);

CREATE OR REPLACE FUNCTION public.get_person_account(target_person_id uuid)
RETURNS SETOF public.person_account_data
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
    IF NOT (
        public.is_admin()
        OR (public.is_editor() AND public.can_view_person(target_person_id))
    ) THEN
        RAISE EXCEPTION 'Bạn không có quyền xem thông tin này.';
    END IF;

    RETURN QUERY
    SELECT p.id, au.email::text, p.role, p.is_active
    FROM public.profiles p
    JOIN auth.users au ON au.id = p.id
    WHERE p.person_id = target_person_id;
END;
$$;
REVOKE ALL ON FUNCTION public.get_person_account(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_person_account(uuid) TO authenticated;

-- 8. RPC: gán tài khoản cho person (tìm-hoặc-tạo + liên kết, trong 1 transaction)
-- - Admin: gán bất kỳ person nào, vai trò 'editor' hoặc 'member'.
-- - Editor: chỉ vai trò 'member', chỉ person trong tập hiển thị của mình,
--   và không được đụng tới tài khoản đã có role admin/editor.
-- - Tài khoản tạo mới qua luồng này được kích hoạt ngay (is_active = true).
-- IMPORTANT: các cột token của auth.users PHẢI là '' (chuỗi rỗng), KHÔNG được NULL —
-- Go scanner của Supabase Auth sẽ crash nếu NULL (giống admin_create_user).
CREATE OR REPLACE FUNCTION public.assign_person_account(
  target_person_id uuid,
  account_email text,
  account_password text,
  account_role text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'auth', 'extensions'
AS $function$
DECLARE
    caller_is_admin boolean;
    existing_user_id uuid;
    existing_role public.user_role_enum;
    existing_person_id uuid;
    new_id uuid;
BEGIN
    caller_is_admin := public.is_admin();

    IF NOT (caller_is_admin OR public.is_editor()) THEN
        RAISE EXCEPTION 'Bạn không có quyền thực hiện thao tác này.';
    END IF;

    IF caller_is_admin THEN
        IF account_role NOT IN ('editor', 'member') THEN
            RAISE EXCEPTION 'Vai trò không hợp lệ. Chỉ có thể gán vai trò editor hoặc member.';
        END IF;
    ELSE
        IF account_role <> 'member' THEN
            RAISE EXCEPTION 'Biên tập viên chỉ có thể gán tài khoản với vai trò member.';
        END IF;
        -- can_view_person trả về false khi editor chưa được liên kết person nào
        IF NOT public.can_view_person(target_person_id) THEN
            RAISE EXCEPTION 'Bạn không có quyền gán tài khoản cho thành viên này.';
        END IF;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.persons WHERE id = target_person_id) THEN
        RAISE EXCEPTION 'Không tìm thấy thành viên này.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.profiles WHERE person_id = target_person_id) THEN
        RAISE EXCEPTION 'Thành viên này đã được liên kết với một tài khoản khác.';
    END IF;

    SELECT au.id, p.role, p.person_id
    INTO existing_user_id, existing_role, existing_person_id
    FROM auth.users au
    LEFT JOIN public.profiles p ON p.id = au.id
    WHERE lower(au.email) = lower(account_email);

    IF existing_user_id IS NOT NULL THEN
        IF existing_person_id IS NOT NULL THEN
            RAISE EXCEPTION 'Email này đã được liên kết với một thành viên khác.';
        END IF;
        IF NOT caller_is_admin AND existing_role IN ('admin', 'editor') THEN
            RAISE EXCEPTION 'Biên tập viên chỉ có thể liên kết tài khoản member.';
        END IF;

        -- Không hạ cấp tài khoản admin qua luồng này; các role khác cập nhật theo account_role
        UPDATE public.profiles
        SET role = CASE WHEN role = 'admin' THEN role ELSE account_role::public.user_role_enum END,
            person_id = target_person_id
        WHERE id = existing_user_id;

        IF NOT FOUND THEN
            INSERT INTO public.profiles (id, role, is_active, person_id, created_at, updated_at)
            VALUES (existing_user_id, account_role::public.user_role_enum, true, target_person_id, now(), now());
        END IF;

        RETURN existing_user_id;
    END IF;

    -- Email chưa có tài khoản: bắt buộc mật khẩu để tạo mới
    IF account_password IS NULL OR length(account_password) < 6 THEN
        RAISE EXCEPTION 'Email này chưa có tài khoản. Cần mật khẩu (ít nhất 6 ký tự) để tạo mới.';
    END IF;

    new_id := gen_random_uuid();

    INSERT INTO auth.users (
        id, instance_id, aud, role, email, encrypted_password,
        email_confirmed_at,         -- Auto-verify: skip email confirmation
        confirmation_token,         -- Must be '' not NULL (Supabase Auth Go scanner)
        recovery_token,             -- Must be '' not NULL
        email_change_token_new,     -- Must be '' not NULL
        email_change_token_current, -- Must be '' not NULL
        reauthentication_token,     -- Must be '' not NULL
        email_change,               -- Must be '' not NULL
        phone_change,               -- Must be '' not NULL
        phone_change_token,         -- Must be '' not NULL
        raw_app_meta_data, raw_user_meta_data, created_at, updated_at
    )
    VALUES (
        new_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
        account_email, extensions.crypt(account_password, extensions.gen_salt('bf')),
        now(),
        '', '', '', '', '', '', '', '',
        '{"provider":"email","providers":["email"]}', '{}', now(), now()
    );

    -- Supabase Auth yêu cầu bản ghi identity email tương ứng khi tạo user thủ công
    INSERT INTO auth.identities (
        id, user_id, provider_id, identity_data, provider,
        last_sign_in_at, created_at, updated_at
    )
    VALUES (
        gen_random_uuid(), new_id, new_id::text,
        jsonb_build_object('sub', new_id::text, 'email', account_email, 'email_verified', true, 'phone_verified', false),
        'email', now(), now(), now()
    );

    -- Trigger on_auth_user_created đã tạo sẵn profile 'member' → cập nhật lại
    INSERT INTO public.profiles (id, role, is_active, person_id, created_at, updated_at)
    VALUES (new_id, account_role::public.user_role_enum, true, target_person_id, now(), now())
    ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role, is_active = EXCLUDED.is_active, person_id = EXCLUDED.person_id;

    RETURN new_id;
EXCEPTION
    WHEN unique_violation THEN
        -- Phòng race với idx_profiles_person_id_unique / email trùng
        RAISE EXCEPTION 'Liên kết thất bại: email hoặc thành viên này vừa được liên kết với tài khoản khác.';
END;
$function$;
REVOKE ALL ON FUNCTION public.assign_person_account(uuid, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.assign_person_account(uuid, text, text, text) TO authenticated;

-- 9. RPC: hủy liên kết tài khoản khỏi person
CREATE OR REPLACE FUNCTION public.unassign_person_account(target_person_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    linked_role public.user_role_enum;
BEGIN
    IF NOT (public.is_admin() OR public.is_editor()) THEN
        RAISE EXCEPTION 'Bạn không có quyền thực hiện thao tác này.';
    END IF;

    SELECT role INTO linked_role FROM public.profiles WHERE person_id = target_person_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Thành viên này chưa được liên kết với tài khoản nào.';
    END IF;

    IF NOT public.is_admin() THEN
        IF NOT public.can_view_person(target_person_id) THEN
            RAISE EXCEPTION 'Bạn không có quyền hủy liên kết cho thành viên này.';
        END IF;
        IF linked_role <> 'member' THEN
            RAISE EXCEPTION 'Biên tập viên chỉ có thể hủy liên kết tài khoản member.';
        END IF;
    END IF;

    UPDATE public.profiles SET person_id = NULL WHERE person_id = target_person_id;
    IF NOT FOUND THEN
        -- Phòng race: liên kết vừa bị gỡ giữa lúc kiểm tra và cập nhật
        RAISE EXCEPTION 'Thành viên này chưa được liên kết với tài khoản nào.';
    END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.unassign_person_account(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.unassign_person_account(uuid) TO authenticated;
