"use server";

import { UserRole } from "@/types";
import { getSupabase } from "@/utils/supabase/queries";
import { revalidatePath } from "next/cache";

const EMAIL_REGEX = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export async function changeUserRole(userId: string, newRole: UserRole) {
  const supabase = await getSupabase();
  const { error } = await supabase.rpc("set_user_role", {
    target_user_id: userId,
    new_role: newRole,
  });

  if (error) {
    console.error("Failed to change user role:", error);
    return { error: error.message };
  }

  revalidatePath("/dashboard/users");
  return { success: true };
}

export async function deleteUser(userId: string) {
  const supabase = await getSupabase();
  const { error } = await supabase.rpc("delete_user", {
    target_user_id: userId,
  });

  if (error) {
    console.error("Failed to delete user:", error);
    return { error: error.message };
  }

  revalidatePath("/dashboard/users");
  return { success: true };
}

export async function adminCreateUser(formData: FormData) {
  const email = formData.get("email")?.toString();
  const password = formData.get("password")?.toString();
  const role = formData.get("role")?.toString() || "member";

  if (role !== "admin" && role !== "editor" && role !== "member") {
    return { error: "Vai trò không hợp lệ." };
  }

  const isActiveStr = formData.get("is_active")?.toString();
  const isActive = isActiveStr === "false" ? false : true;
  const personId = formData.get("person_id")?.toString() || null;

  if (!email || !password) {
    return { error: "Email và mật khẩu là bắt buộc." };
  }

  if (!EMAIL_REGEX.test(email)) {
    return { error: "Email không hợp lệ." };
  }

  const supabase = await getSupabase();

  const { error } = await supabase.rpc("admin_create_user", {
    new_email: email,
    new_password: password,
    new_role: role,
    new_active: isActive,
    new_person_id: personId,
  });

  if (error) {
    console.error("Failed to create user:", error);
    return { error: error.message };
  }

  revalidatePath("/dashboard/users");
  return { success: true };
}

// Gán/hủy gán thành viên cho tài khoản có sẵn (personId = null để hủy liên kết)
export async function setUserPerson(userId: string, personId: string | null) {
  const supabase = await getSupabase();
  const { error } = await supabase.rpc("set_user_person", {
    target_user_id: userId,
    new_person_id: personId,
  });

  if (error) {
    console.error("Failed to set user person:", error);
    return { error: error.message };
  }

  revalidatePath("/dashboard/users");
  // Trang chi tiết thành viên cũng hiển thị tài khoản liên kết
  if (personId) {
    revalidatePath(`/dashboard/members/${personId}`);
  }
  return { success: true };
}

export async function toggleUserStatus(userId: string, newStatus: boolean) {
  const supabase = await getSupabase();
  const { error } = await supabase.rpc("set_user_active_status", {
    target_user_id: userId,
    new_status: newStatus,
  });

  if (error) {
    console.error("Failed to change user status:", error);
    return { error: error.message };
  }

  revalidatePath("/dashboard/users");
  return { success: true };
}
