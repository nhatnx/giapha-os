-- ==========================================
-- GIAPHA-OS DATABASE SCHEMA
-- ==========================================

-- EXTENSIONS
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- ENUMS
-- Gender types for family members
DO $$ BEGIN
    CREATE TYPE public.gender_enum AS ENUM ('male', 'female', 'other');
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- Relationship types between family members
DO $$ BEGIN
    CREATE TYPE public.relationship_type_enum AS ENUM ('marriage', 'biological_child', 'adopted_child');
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- System user roles
DO $$ BEGIN
    CREATE TYPE public.user_role_enum AS ENUM ('admin', 'editor', 'member');
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- ==========================================
-- UTILITY FUNCTIONS
-- ==========================================

-- Function to automatically update 'updated_at' timestamps
CREATE OR REPLACE FUNCTION public.handle_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- ==========================================
-- TABLES (Data Preservation: No DROP TABLE commands)
-- ==========================================

-- PROFILES (Application users linked to Auth)
CREATE TABLE IF NOT EXISTS public.profiles (
  id UUID REFERENCES auth.users(id) ON DELETE CASCADE PRIMARY KEY,
  role public.user_role_enum DEFAULT 'member' NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- PERSONS (Core entity for family tree)
CREATE TABLE IF NOT EXISTS public.persons (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  full_name TEXT NOT NULL,
  gender public.gender_enum NOT NULL,
  
  -- Date components (allows for partial dates where only year is known)
  birth_year INT,
  birth_month INT,
  birth_day INT,
  death_year INT,
  death_month INT,
  death_day INT,
  death_lunar_year INT,
  death_lunar_month INT,
  death_lunar_day INT,
  
  is_deceased BOOLEAN NOT NULL DEFAULT FALSE,
  is_in_law BOOLEAN NOT NULL DEFAULT FALSE,
  birth_order INT,
  generation INT,
  other_names TEXT,
  avatar_url TEXT,
  note TEXT,
  
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Liên kết tài khoản với thành viên trong cây (đặt sau persons vì có FK;
-- profiles được tạo trước persons nên không khai báo cột này trong CREATE TABLE)
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS person_id UUID REFERENCES public.persons(id) ON DELETE SET NULL;

-- Người tạo person — editor luôn thấy/sửa được person do chính mình tạo, kể cả khi
-- chưa nối vào nhánh (vd. vừa tạo xong, chưa thêm quan hệ)
ALTER TABLE public.persons
  ADD COLUMN IF NOT EXISTS created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid();

-- PERSON_DETAILS_PRIVATE (Sensitive data with restricted RLS)
CREATE TABLE IF NOT EXISTS public.person_details_private (
  person_id UUID REFERENCES public.persons(id) ON DELETE CASCADE PRIMARY KEY,
  phone_number TEXT,
  occupation TEXT,
  current_residence TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- RELATIONSHIPS (Links between persons)
CREATE TABLE IF NOT EXISTS public.relationships (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  type public.relationship_type_enum NOT NULL,
  person_a UUID REFERENCES public.persons(id) ON DELETE CASCADE NOT NULL,
  person_b UUID REFERENCES public.persons(id) ON DELETE CASCADE NOT NULL,
  note TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  
  -- Prevent self-relationships
  CONSTRAINT no_self_relationship CHECK (person_a != person_b),
  
  -- Ensure unique relationships between pairs for a specific type
  UNIQUE(person_a, person_b, type)
);

-- CUSTOM_EVENTS (User-created events)
CREATE TABLE IF NOT EXISTS public.custom_events (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  name TEXT NOT NULL,
  content TEXT,
  event_date DATE NOT NULL,
  location TEXT,
  created_by UUID REFERENCES public.profiles(id) DEFAULT auth.uid(),
  
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- ==========================================
-- INDEXES
-- ==========================================

-- Relationship lookups
CREATE INDEX IF NOT EXISTS idx_relationships_person_a ON public.relationships(person_a);
CREATE INDEX IF NOT EXISTS idx_relationships_person_b ON public.relationships(person_b);
CREATE INDEX IF NOT EXISTS idx_relationships_type ON public.relationships(type);

-- Person filtering and sorting
CREATE INDEX IF NOT EXISTS idx_persons_full_name ON public.persons(full_name);
CREATE INDEX IF NOT EXISTS idx_persons_generation ON public.persons(generation);
CREATE INDEX IF NOT EXISTS idx_persons_gender ON public.persons(gender);
CREATE INDEX IF NOT EXISTS idx_persons_is_deceased ON public.persons(is_deceased);
CREATE INDEX IF NOT EXISTS idx_persons_birth_year ON public.persons(birth_year);

-- Profile lookups
CREATE INDEX IF NOT EXISTS idx_profiles_role ON public.profiles(role);
CREATE INDEX IF NOT EXISTS idx_profiles_is_active ON public.profiles(is_active);

-- Mỗi person chỉ được liên kết với tối đa 1 tài khoản (NULL không giới hạn)
CREATE UNIQUE INDEX IF NOT EXISTS idx_profiles_person_id_unique
  ON public.profiles(person_id) WHERE person_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_persons_created_by ON public.persons(created_by);

-- Custom events lookups
CREATE INDEX IF NOT EXISTS idx_custom_events_date ON public.custom_events(event_date);
CREATE INDEX IF NOT EXISTS idx_custom_events_created_by ON public.custom_events(created_by);

-- ==========================================
-- RLS POLICIES
-- ==========================================

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.persons ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.person_details_private ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.relationships ENABLE ROW LEVEL SECURITY;

-- Helper function to check if user is admin
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS BOOLEAN AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role = 'admin'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Helper function to check if user is editor
CREATE OR REPLACE FUNCTION PUBLIC.IS_EDITOR()
RETURNS BOOLEAN
LANGUAGE PLPGSQL
SECURITY DEFINER
SET SEARCH_PATH = PUBLIC
AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role = 'editor'
  );
END;
$$;
revoke all on function public.is_editor() from public;
grant execute on function public.is_editor() to authenticated;

-- Hàm tính tập person hiển thị cho 1 gốc = những người có HUYẾT THỐNG với gốc
-- + vợ/chồng của họ:
--   1. ancestors: gốc + toàn bộ tổ tiên (cha mẹ, ông bà, ...)
--   2. blood: toàn bộ hậu duệ của mọi người trong ancestors → gồm anh chị em,
--      cô dì chú bác, anh chị em họ, cháu, ... (mọi người chung tổ tiên với gốc)
--   3. + vợ/chồng của từng người trong blood (CHỈ 1 bậc: không lan sang cha mẹ,
--      anh chị em hay con riêng của vợ/chồng — đó là nhánh không cùng huyết thống)
-- Con dâu/con rể (persons.is_in_law = true): thấy GỘP cả nhánh huyết thống của
-- chính mình lẫn nhánh của vợ/chồng (bước 1 bắt đầu từ cả gốc và vợ/chồng).
-- Quy ước quan hệ cha/mẹ-con: person_a = cha/mẹ, person_b = con.
-- Con nuôi (adopted_child) được tính như huyết thống.
-- Chỉ dùng nội bộ (được gọi từ các hàm SECURITY DEFINER khác) — không grant cho authenticated
-- vì nếu gọi trực tiếp qua PostgREST sẽ lộ cấu trúc cây từ UUID bất kỳ.
CREATE OR REPLACE FUNCTION public.get_visible_person_ids(root_person_id uuid)
RETURNS TABLE(person_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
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

-- Helper: person_id đang liên kết với tài khoản hiện tại (NULL nếu chưa liên kết)
CREATE OR REPLACE FUNCTION public.current_person_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT person_id FROM public.profiles WHERE id = auth.uid(); $$;
REVOKE ALL ON FUNCTION public.current_person_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.current_person_id() TO authenticated;

-- Tập person hiển thị của CHÍNH tài khoản hiện tại — dùng trong RLS policy.
-- = nhánh của person đã liên kết + các person do chính tài khoản tạo ra.
-- Với editor đây cũng là phạm vi được GHI (thêm/sửa/xoá person và quan hệ).
-- (Policy chạy với quyền của người truy vấn nên hàm này phải grant cho authenticated;
-- nó chỉ trả về tập của chính caller nên không lộ thêm dữ liệu.)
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

-- Kiểm tra 1 person có nằm trong tập hiển thị của caller không
-- (dùng cho kiểm tra đơn lẻ trong các RPC liên kết tài khoản)
CREATE OR REPLACE FUNCTION public.can_view_person(target_person_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT public.is_admin()
    OR EXISTS (SELECT 1 FROM public.get_my_visible_person_ids() v WHERE v.person_id = target_person_id);
$$;
REVOKE ALL ON FUNCTION public.can_view_person(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_view_person(uuid) TO authenticated;

-- PROFILES POLICIES
DROP POLICY IF EXISTS "Users can view own profile" ON public.profiles;
CREATE POLICY "Users can view own profile" ON public.profiles FOR SELECT USING (auth.uid() = id);

DROP POLICY IF EXISTS "Admins can view all profiles" ON public.profiles;
CREATE POLICY "Admins can view all profiles" ON public.profiles FOR SELECT USING (public.is_admin());

-- PERSONS POLICIES
-- Chỉ thấy person trong tập hiển thị của tài khoản (admin thấy tất cả;
-- tài khoản chưa liên kết person nào thấy cây rỗng).
-- `created_by = auth.uid()` phải kiểm tra trực tiếp trên dòng: hàm STABLE
-- get_my_visible_person_ids() không thấy dòng vừa INSERT trong cùng câu lệnh,
-- nên INSERT ... RETURNING của editor sẽ bị chặn nếu chỉ dựa vào hàm.
DROP POLICY IF EXISTS "Enable read access for authenticated users" ON public.persons;
DROP POLICY IF EXISTS "Scoped read access for authenticated users" ON public.persons;
CREATE POLICY "Scoped read access for authenticated users" ON public.persons
FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR created_by = auth.uid()
  OR id IN (SELECT person_id FROM public.get_my_visible_person_ids())
);

DROP POLICY IF EXISTS "Admins can manage persons" ON public.persons;
DROP POLICY IF EXISTS "Admins can insert persons" ON public.persons;
DROP POLICY IF EXISTS "Admins can update persons" ON public.persons;
DROP POLICY IF EXISTS "Admins can delete persons" ON public.persons;

-- Admin ghi toàn bộ. Editor chỉ ghi trong phạm vi của mình (get_my_visible_person_ids);
-- person editor tạo mới phải ghi created_by = chính editor (mặc định auth.uid())
-- để nó thuộc phạm vi của editor ngay khi tạo.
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

-- PERSON_DETAILS_PRIVATE POLICIES
DROP POLICY IF EXISTS "Admins can view private details" ON public.person_details_private;
CREATE POLICY "Admins can view private details" ON public.person_details_private FOR SELECT TO authenticated USING (public.is_admin());

DROP POLICY IF EXISTS "Admins can manage private details" ON public.person_details_private;
CREATE POLICY "Admins can manage private details" ON public.person_details_private FOR ALL TO authenticated USING (public.is_admin());

-- RELATIONSHIPS POLICIES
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

DROP POLICY IF EXISTS "Admins can manage relationships" ON public.relationships;
DROP POLICY IF EXISTS "Admins can insert relationships" ON public.relationships;
DROP POLICY IF EXISTS "Admins can update relationships" ON public.relationships;
DROP POLICY IF EXISTS "Admins can delete relationships" ON public.relationships;

-- Editor chỉ thêm/sửa/xoá quan hệ khi CẢ HAI đầu thuộc phạm vi của mình —
-- tránh việc nối person ngoài nhánh vào để tự mở rộng phạm vi xem.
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

-- CUSTOM_EVENTS POLICIES
ALTER TABLE public.custom_events ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Enable read access for authenticated users" ON public.custom_events;
CREATE POLICY "Enable read access for authenticated users" ON public.custom_events FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Authenticated users can insert custom events" ON public.custom_events;
CREATE POLICY "Authenticated users can insert custom events" ON public.custom_events FOR INSERT TO authenticated WITH CHECK (auth.uid() = created_by);

DROP POLICY IF EXISTS "Users can update own custom events" ON public.custom_events;
CREATE POLICY "Users can update own custom events" ON public.custom_events FOR UPDATE TO authenticated USING (auth.uid() = created_by OR public.is_admin());

DROP POLICY IF EXISTS "Users can delete own custom events" ON public.custom_events;
CREATE POLICY "Users can delete own custom events" ON public.custom_events FOR DELETE TO authenticated USING (auth.uid() = created_by OR public.is_admin());

-- ==========================================
-- TRIGGERS
-- ==========================================

-- 1. Updated At Triggers
DROP TRIGGER IF EXISTS tr_profiles_updated_at ON public.profiles;
CREATE TRIGGER tr_profiles_updated_at BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS tr_persons_updated_at ON public.persons;
CREATE TRIGGER tr_persons_updated_at BEFORE UPDATE ON public.persons FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS tr_person_details_private_updated_at ON public.person_details_private;
CREATE TRIGGER tr_person_details_private_updated_at BEFORE UPDATE ON public.person_details_private FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS tr_relationships_updated_at ON public.relationships;
CREATE TRIGGER tr_relationships_updated_at BEFORE UPDATE ON public.relationships FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS tr_custom_events_updated_at ON public.custom_events;
CREATE TRIGGER tr_custom_events_updated_at BEFORE UPDATE ON public.custom_events FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

-- 2. Handle new user signup (Profile creation)
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger 
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public, auth
AS $$
DECLARE
  is_first_user boolean;
BEGIN
  -- Check if this is the first user (count will be 1 as this is AFTER INSERT)
  SELECT count(*) = 1 FROM auth.users INTO is_first_user;

  INSERT INTO public.profiles (id, role, is_active)
  VALUES (
    new.id, 
    CASE WHEN is_first_user THEN 'admin'::public.user_role_enum ELSE 'member'::public.user_role_enum END,
    true
  );

  UPDATE public.profiles 
  SET is_active = true 
  WHERE id = new.id AND is_first_user = true;

  RETURN new;
END;
$$;

-- 3. Auto-confirm first user (Email verification)
CREATE OR REPLACE FUNCTION public.handle_first_user_confirmation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = auth
AS $$
BEGIN
  -- If no users exist yet, auto-confirm this first one
  IF NOT EXISTS (SELECT 1 FROM auth.users) THEN
    NEW.email_confirmed_at := NOW();
    NEW.last_sign_in_at := NOW();
  END IF;
  RETURN NEW;
END;
$$;

-- Trigger for profile creation
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE PROCEDURE public.handle_new_user();

-- Trigger for auto-confirmation
DROP TRIGGER IF EXISTS on_auth_user_created_confirm ON auth.users;
CREATE TRIGGER on_auth_user_created_confirm
  BEFORE INSERT ON auth.users
  FOR EACH ROW EXECUTE PROCEDURE public.handle_first_user_confirmation();

-- ==========================================
-- STORAGE POLICIES
-- ==========================================

-- Initialize 'avatars' bucket
INSERT INTO storage.buckets (id, name, public) 
VALUES ('avatars', 'avatars', true) 
ON CONFLICT (id) DO UPDATE SET public = true;

DROP POLICY IF EXISTS "Avatar images are publicly accessible." ON storage.objects;
CREATE POLICY "Avatar images are publicly accessible." ON storage.objects FOR SELECT USING ( bucket_id = 'avatars' );

DROP POLICY IF EXISTS "Users can upload avatars." ON storage.objects;
CREATE POLICY "Users can upload avatars." ON storage.objects FOR INSERT WITH CHECK ( bucket_id = 'avatars' AND auth.role() = 'authenticated' );

DROP POLICY IF EXISTS "Users can update avatars." ON storage.objects;
CREATE POLICY "Users can update avatars." ON storage.objects FOR UPDATE USING ( bucket_id = 'avatars' AND auth.role() = 'authenticated' );

DROP POLICY IF EXISTS "Users can delete avatars." ON storage.objects;
CREATE POLICY "Users can delete avatars." ON storage.objects FOR DELETE USING ( bucket_id = 'avatars' AND auth.role() = 'authenticated' );

-- ==========================================
-- ADMIN RPC FUNCTIONS
-- ==========================================

-- Custom type for get_admin_users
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

-- 1. Get List of Users for Admin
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

-- 2. Update User Role
CREATE OR REPLACE FUNCTION public.set_user_role(target_user_id uuid, new_role text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin') THEN
        RAISE EXCEPTION 'Access denied.';
    END IF;

    UPDATE public.profiles
    SET role = new_role::public.user_role_enum
    WHERE id = target_user_id;
END;
$$;

-- 3. Delete User Account
CREATE OR REPLACE FUNCTION public.delete_user(target_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin') THEN
        RAISE EXCEPTION 'Access denied.';
    END IF;
    
    IF auth.uid() = target_user_id THEN
        RAISE EXCEPTION 'Cannot delete yourself.';
    END IF;

    DELETE FROM auth.users WHERE id = target_user_id;
END;
$$;

-- 4. Admin Create New User
-- IMPORTANT: All token/string columns MUST be set to '' (empty string), NOT NULL.
-- Supabase Auth's Go scanner crashes with "converting NULL to string is unsupported"
-- if any of these fields are NULL.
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

-- 5. Set User Active Status (Approve/Block)
CREATE OR REPLACE FUNCTION public.set_user_active_status(target_user_id uuid, new_status boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin') THEN
        RAISE EXCEPTION 'Access denied.';
    END IF;

    UPDATE public.profiles
    SET is_active = new_status
    WHERE id = target_user_id;
END;
$$;

-- 6. Gán/hủy gán thành viên cho tài khoản có sẵn (admin-only)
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

-- ==========================================
-- PERSON ACCOUNT RPC FUNCTIONS
-- (Liên kết tài khoản với thành viên trong cây)
-- ==========================================

-- Custom type for get_person_account
DROP TYPE IF EXISTS public.person_account_data CASCADE;
CREATE TYPE public.person_account_data AS (
    user_id uuid,
    email text,
    role public.user_role_enum,
    is_active boolean
);

-- 1. Xem tài khoản đang liên kết với 1 person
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

-- 2. Gán tài khoản cho person (tìm-hoặc-tạo + liên kết, trong 1 transaction)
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

-- 3. Hủy liên kết tài khoản khỏi person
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

-- ========================================================
-- 9. GALLERY MODULE
-- ========================================================

-- Add gallery table
CREATE TABLE public.gallery_items (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  title text NOT NULL,
  description text,
  image_url text NOT NULL,
  event_date date,
  created_at timestamptz DEFAULT now() NOT NULL,
  created_by uuid REFERENCES auth.users(id)
);

-- Enable RLS
ALTER TABLE public.gallery_items ENABLE ROW LEVEL SECURITY;

-- Policy: Ai cũng xem được
CREATE POLICY "Enable read access for all users" ON public.gallery_items FOR SELECT USING (true);

-- Policy: User đăng nhập mới được thêm
CREATE POLICY "Enable insert for authenticated users only" ON public.gallery_items FOR INSERT WITH CHECK (auth.uid() = created_by);

-- Policy: Chỉ admin hoặc người tạo mới được sửa
CREATE POLICY "Enable update for admin and owner" ON public.gallery_items FOR UPDATE USING (
  auth.uid() = created_by OR 
  EXISTS (SELECT 1 FROM public.profiles WHERE profiles.id = auth.uid() AND profiles.role = 'admin')
);

-- Policy: Chỉ admin hoặc người tạo mới được xóa
CREATE POLICY "Enable delete for admin and owner" ON public.gallery_items FOR DELETE USING (
  auth.uid() = created_by OR 
  EXISTS (SELECT 1 FROM public.profiles WHERE profiles.id = auth.uid() AND profiles.role = 'admin')
);

-- ========================================================
-- 10. STORAGE BUCKETS
-- ========================================================

-- Create storage bucket for gallery
INSERT INTO storage.buckets (id, name, public)
VALUES ('gallery', 'gallery', true)
ON CONFLICT (id) DO NOTHING;

-- Storage policies
CREATE POLICY "Public Access"
ON storage.objects FOR SELECT
USING ( bucket_id = 'gallery' );

CREATE POLICY "Authenticated users can upload"
ON storage.objects FOR INSERT
WITH CHECK ( bucket_id = 'gallery' AND auth.role() = 'authenticated' );

CREATE POLICY "Admin and owner can update"
ON storage.objects FOR UPDATE
USING ( bucket_id = 'gallery' AND (auth.uid() = owner OR EXISTS (SELECT 1 FROM public.profiles WHERE profiles.id = auth.uid() AND profiles.role = 'admin')) );

CREATE POLICY "Admin and owner can delete"
ON storage.objects FOR DELETE
USING ( bucket_id = 'gallery' AND (auth.uid() = owner OR EXISTS (SELECT 1 FROM public.profiles WHERE profiles.id = auth.uid() AND profiles.role = 'admin')) );
