-- ==========================================
-- ADMIN: GÁN THÀNH VIÊN TỪ TRANG QUẢN LÝ NGƯỜI DÙNG
-- Cho phép admin liên kết tài khoản với thành viên (persons) ngay từ
-- màn hình tạo tài khoản mới và bảng quản lý người dùng:
-- - get_admin_users trả thêm person_id + person_full_name
-- - admin_create_user nhận thêm new_person_id (tùy chọn)
-- - RPC mới set_user_person để gán/hủy gán thành viên cho tài khoản có sẵn
-- ==========================================

-- 1. Mở rộng admin_user_data với thông tin thành viên liên kết
-- (DROP TYPE ... CASCADE sẽ kéo theo get_admin_users — tạo lại ngay bên dưới)
DROP TYPE IF EXISTS public.admin_user_data CASCADE;
CREATE TYPE public.admin_user_data AS (
    id uuid,
    email text,
    role public.user_role_enum,
    created_at timestamptz,
    is_active boolean,
    person_id uuid,
    person_full_name text
);

CREATE OR REPLACE FUNCTION public.get_admin_users()
RETURNS SETOF public.admin_user_data
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin') THEN
        RAISE EXCEPTION 'Access denied.';
    END IF;

    RETURN QUERY
    SELECT au.id, au.email::text, p.role, au.created_at, p.is_active, p.person_id, ps.full_name
    FROM auth.users au
    LEFT JOIN public.profiles p ON au.id = p.id
    LEFT JOIN public.persons ps ON ps.id = p.person_id
    ORDER BY au.created_at DESC;
END;
$$;

-- 2. admin_create_user nhận thêm new_person_id (tùy chọn) để liên kết ngay khi tạo
-- (đổi chữ ký hàm nên phải DROP bản cũ; DEFAULT NULL giữ tương thích lời gọi 4 tham số)
DROP FUNCTION IF EXISTS public.admin_create_user(text, text, text, boolean);
CREATE OR REPLACE FUNCTION public.admin_create_user(
  new_email text,
  new_password text,
  new_role text,
  new_active boolean,
  new_person_id uuid DEFAULT NULL
)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'extensions'
AS $function$
DECLARE
    new_id uuid;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin') THEN
        RAISE EXCEPTION 'Access denied.';
    END IF;

    IF new_person_id IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM public.persons WHERE id = new_person_id) THEN
            RAISE EXCEPTION 'Không tìm thấy thành viên này.';
        END IF;
        IF EXISTS (SELECT 1 FROM public.profiles WHERE person_id = new_person_id) THEN
            RAISE EXCEPTION 'Thành viên này đã được liên kết với một tài khoản khác.';
        END IF;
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
        new_email, extensions.crypt(new_password, extensions.gen_salt('bf')),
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
        jsonb_build_object('sub', new_id::text, 'email', new_email, 'email_verified', true, 'phone_verified', false),
        'email', now(), now(), now()
    );

    INSERT INTO public.profiles (id, role, is_active, person_id, created_at, updated_at)
    VALUES (new_id, new_role::public.user_role_enum, new_active, new_person_id, now(), now())
    ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role, is_active = EXCLUDED.is_active, person_id = EXCLUDED.person_id;

    RETURN new_id;
EXCEPTION
    WHEN unique_violation THEN
        -- Phòng race với idx_profiles_person_id_unique / email trùng
        RAISE EXCEPTION 'Tạo thất bại: email hoặc thành viên này vừa được liên kết với tài khoản khác.';
END;
$function$;

-- 3. RPC: gán/hủy gán thành viên cho tài khoản có sẵn (admin-only)
-- new_person_id = NULL → hủy liên kết
CREATE OR REPLACE FUNCTION public.set_user_person(target_user_id uuid, new_person_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Bạn không có quyền thực hiện thao tác này.';
    END IF;

    IF new_person_id IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM public.persons WHERE id = new_person_id) THEN
            RAISE EXCEPTION 'Không tìm thấy thành viên này.';
        END IF;
        IF EXISTS (
            SELECT 1 FROM public.profiles
            WHERE person_id = new_person_id AND id <> target_user_id
        ) THEN
            RAISE EXCEPTION 'Thành viên này đã được liên kết với một tài khoản khác.';
        END IF;
    END IF;

    UPDATE public.profiles SET person_id = new_person_id WHERE id = target_user_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Không tìm thấy người dùng này.';
    END IF;
EXCEPTION
    WHEN unique_violation THEN
        -- Phòng race với idx_profiles_person_id_unique
        RAISE EXCEPTION 'Liên kết thất bại: thành viên này vừa được liên kết với tài khoản khác.';
END;
$$;
REVOKE ALL ON FUNCTION public.set_user_person(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_user_person(uuid, uuid) TO authenticated;
