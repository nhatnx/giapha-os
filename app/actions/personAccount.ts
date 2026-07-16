"use server";

import { PersonAccountData } from "@/types";
import { getSupabase } from "@/utils/supabase/queries";
import { revalidatePath } from "next/cache";

const EMAIL_REGEX = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export async function getPersonAccount(
  personId: string,
): Promise<PersonAccountData | null> {
  const supabase = await getSupabase();
  const { data, error } = await supabase.rpc("get_person_account", {
    target_person_id: personId,
  });

  if (error) {
    console.error("Failed to get person account:", error);
    return null;
  }

  return data?.[0] ?? null;
}

export async function assignPersonAccount(
  personId: string,
  formData: FormData,
) {
  const email = formData.get("email")?.toString().trim();
  const password = formData.get("password")?.toString() || null;
  const role = formData.get("role")?.toString() || "member";

  if (!email) {
    return { error: "Email là bắt buộc." };
  }

  if (!EMAIL_REGEX.test(email)) {
    return { error: "Email không hợp lệ." };
  }

  if (role !== "editor" && role !== "member") {
    return { error: "Vai trò không hợp lệ." };
  }

  if (password && password.length < 6) {
    return { error: "Mật khẩu phải có ít nhất 6 ký tự." };
  }

  const supabase = await getSupabase();

  const { error } = await supabase.rpc("assign_person_account", {
    target_person_id: personId,
    account_email: email,
    account_password: password,
    account_role: role,
  });

  if (error) {
    console.error("Failed to assign person account:", error);
    return { error: error.message };
  }

  revalidatePath(`/dashboard/members/${personId}`);
  revalidatePath("/dashboard/users");
  return { success: true };
}

export async function unassignPersonAccount(personId: string) {
  const supabase = await getSupabase();
  const { error } = await supabase.rpc("unassign_person_account", {
    target_person_id: personId,
  });

  if (error) {
    console.error("Failed to unassign person account:", error);
    return { error: error.message };
  }

  revalidatePath(`/dashboard/members/${personId}`);
  revalidatePath("/dashboard/users");
  return { success: true };
}
