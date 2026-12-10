"use client";

import {
  assignPersonAccount,
  getPersonAccount,
  unassignPersonAccount,
} from "@/app/actions/personAccount";
import config from "@/app/config";
import { PersonAccountData } from "@/types";
import { AnimatePresence, motion } from "framer-motion";
import { Link2Off, UserPlus } from "lucide-react";
import { useEffect, useState } from "react";

interface PersonAccountCardProps {
  personId: string;
  initialLinkedAccount: PersonAccountData | null;
  isAdmin: boolean;
}

interface Notification {
  message: string;
  type: "success" | "error" | "info";
}

// Hiển thị chi tiết tài khoản đã liên kết (email, vai trò, trạng thái)
function LinkedAccountDetails({
  account,
  isSubmitting,
  onUnassign,
}: Readonly<{
  account: PersonAccountData;
  isSubmitting: boolean;
  onUnassign: () => void;
}>) {
  return (
    <div className="space-y-4">
      <div>
        <dt className="text-[11px] font-bold text-stone-500 uppercase tracking-wider mb-1">
          Email
        </dt>
        <dd className="text-stone-900 font-medium bg-white px-3 py-2 rounded-lg border border-stone-200/60 shadow-xs break-all text-sm">
          {account.email}
        </dd>
      </div>
      <div className="flex items-center gap-2">
        <span
          className={`inline-flex items-center px-2 py-1 rounded-md text-xs font-medium ${
            account.role === "admin"
              ? "bg-amber-100 text-amber-800 border border-amber-200"
              : account.role === "editor"
                ? "bg-sky-100 text-sky-800 border border-sky-200"
                : "bg-stone-100 text-stone-600 border border-stone-200"
          }`}
        >
          {account.role}
        </span>
        <span
          className={`inline-flex items-center px-2 py-1 rounded-md text-xs font-medium ${
            account.is_active
              ? "bg-emerald-100 text-emerald-800 border border-emerald-200"
              : "bg-stone-100 text-stone-800 border border-stone-200"
          }`}
        >
          {account.is_active ? "Đã duyệt" : "Chờ duyệt"}
        </span>
      </div>
      <button
        onClick={onUnassign}
        disabled={isSubmitting}
        className="w-full flex items-center justify-center gap-2 px-3 py-2 text-sm font-medium text-red-700 bg-red-50 hover:bg-red-100 border border-red-200/60 rounded-lg transition-colors disabled:opacity-50"
      >
        <Link2Off className="size-4" />
        {isSubmitting ? "Đang xử lý..." : "Huỷ liên kết"}
      </button>
    </div>
  );
}

// Modal gán tài khoản cho thành viên
function AssignAccountModal({
  isAdmin,
  isSubmitting,
  onClose,
  onSubmit,
}: Readonly<{
  isAdmin: boolean;
  isSubmitting: boolean;
  onClose: () => void;
  onSubmit: (e: React.FormEvent<HTMLFormElement>) => void;
}>) {
  return (
    <div className="fixed inset-0 z-60 flex items-center justify-center p-4 bg-stone-900/40 backdrop-blur-sm transition-opacity duration-300">
      <div className="bg-white/95 backdrop-blur-xl rounded-2xl shadow-2xl border border-stone-200/60 w-full max-w-md overflow-hidden transform transition-all">
        <div className="px-6 py-5 border-b border-stone-100/80 flex justify-between items-center bg-stone-50/50">
          <h3 className="text-xl font-serif font-bold text-stone-800">
            Gán Tài Khoản
          </h3>
          <button
            onClick={onClose}
            className="text-stone-400 hover:text-stone-600 transition-colors size-8 flex items-center justify-center hover:bg-stone-100 rounded-full"
          >
            <svg
              className="size-5"
              fill="none"
              viewBox="0 0 24 24"
              stroke="currentColor"
            >
              <path
                strokeLinecap="round"
                strokeLinejoin="round"
                strokeWidth={2}
                d="M6 18L18 6M6 6l12 12"
              />
            </svg>
          </button>
        </div>

        <form onSubmit={onSubmit} className="p-6">
          <div className="space-y-4">
            <div>
              <label
                htmlFor="assign-account-email"
                className="block text-sm font-medium text-stone-700 mb-1"
              >
                Email <span className="text-red-500">*</span>
              </label>
              <input
                id="assign-account-email"
                type="email"
                name="email"
                required
                className="w-full px-3 py-2 sm:py-2.5 bg-white text-stone-900 placeholder-stone-400 border border-stone-300 rounded-lg shadow-sm focus:outline-none focus:ring-1 focus:ring-amber-500 focus:border-amber-500 transition-colors"
                placeholder="email@example.com"
              />
            </div>

            <div>
              <label
                htmlFor="assign-account-password"
                className="block text-sm font-medium text-stone-700 mb-1"
              >
                Mật khẩu
              </label>
              <input
                id="assign-account-password"
                type="password"
                name="password"
                minLength={6}
                className="w-full px-3 py-2 sm:py-2.5 bg-white text-stone-900 placeholder-stone-400 border border-stone-300 rounded-lg shadow-sm focus:outline-none focus:ring-1 focus:ring-amber-500 focus:border-amber-500 transition-colors"
                placeholder="Ít nhất 6 ký tự"
              />
              <p className="mt-1 text-xs text-stone-500">
                Chỉ cần nếu email này chưa có tài khoản.
              </p>
            </div>

            <div>
              {isAdmin ? (
                <>
                  <label
                    htmlFor="assign-account-role"
                    className="block text-sm font-medium text-stone-700 mb-1"
                  >
                    Vai trò
                  </label>
                  <select
                    id="assign-account-role"
                    name="role"
                    className="w-full px-3 py-2 sm:py-2.5 bg-white text-stone-900 placeholder-stone-400 border border-stone-300 rounded-lg shadow-sm focus:outline-none focus:ring-1 focus:ring-amber-500 focus:border-amber-500 transition-colors"
                    defaultValue="member"
                  >
                    <option value="member">Thành viên (Member)</option>
                    <option value="editor">Biên tập (Editor)</option>
                  </select>
                </>
              ) : (
                <>
                  <p className="block text-sm font-medium text-stone-700 mb-1">
                    Vai trò
                  </p>
                  {/* Editor chỉ được gán role member — enforce thật sự ở assign_person_account */}
                  <input type="hidden" name="role" value="member" />
                  <div className="w-full px-3 py-2 sm:py-2.5 bg-stone-50 text-stone-500 border border-stone-200 rounded-lg shadow-sm">
                    Thành viên (Member)
                  </div>
                </>
              )}
            </div>
          </div>

          <div className="mt-8 flex justify-end gap-3 pt-2">
            <button type="button" onClick={onClose} className="btn">
              Hủy
            </button>
            <button type="submit" disabled={isSubmitting} className="btn-primary">
              {isSubmitting ? "Đang xử lý..." : "Gán tài khoản"}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}

export default function PersonAccountCard({
  personId,
  initialLinkedAccount,
  isAdmin,
}: Readonly<PersonAccountCardProps>) {
  const [linkedAccount, setLinkedAccount] = useState<PersonAccountData | null>(
    initialLinkedAccount,
  );
  const [isAssignModalOpen, setIsAssignModalOpen] = useState(false);
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [notification, setNotification] = useState<Notification | null>(null);

  // Chỉ dùng trong event handler (luôn chạy ở client) nên tính tại thời điểm gọi
  const isDemo = () => window.location.hostname === config.demoDomain;

  // Đồng bộ lại khi modal chuyển sang person khác (component không remount):
  // so với props lần render trước thay vì setState trong effect
  const [syncedFrom, setSyncedFrom] = useState({
    personId,
    initialLinkedAccount,
  });
  if (
    syncedFrom.personId !== personId ||
    syncedFrom.initialLinkedAccount !== initialLinkedAccount
  ) {
    setSyncedFrom({ personId, initialLinkedAccount });
    setLinkedAccount(initialLinkedAccount);
  }

  const showNotification = (
    message: string,
    type: "success" | "error" | "info" = "info",
  ) => {
    setNotification({ message, type });
  };

  useEffect(() => {
    if (!notification) return;
    const timeoutId = setTimeout(() => setNotification(null), 5000);
    return () => clearTimeout(timeoutId);
  }, [notification]);

  const handleAssign = async (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    if (isDemo()) {
      showNotification(
        "Đây là trang demo, chức năng gán tài khoản bị hạn chế.",
        "info",
      );
      setIsAssignModalOpen(false);
      return;
    }
    setIsSubmitting(true);
    const formData = new FormData(e.currentTarget);
    try {
      const result = await assignPersonAccount(personId, formData);

      if (result?.error) {
        showNotification(result.error, "error");
        return;
      }

      showNotification("Đã liên kết tài khoản thành công.", "success");
      setIsAssignModalOpen(false);
      // Cập nhật tại chỗ (hoạt động cả trong modal lẫn trang chi tiết)
      const account = await getPersonAccount(personId);
      setLinkedAccount(account);
    } catch (error: unknown) {
      const msg =
        error instanceof Error
          ? error.message
          : "Lỗi không xác định khi gán tài khoản";
      showNotification(msg, "error");
    } finally {
      setIsSubmitting(false);
    }
  };

  const handleUnassign = async () => {
    if (isDemo()) {
      showNotification(
        "Đây là tài khoản demo cho mọi người sử dụng, vui lòng không thay đổi thông tin này.",
        "info",
      );
      return;
    }
    if (
      !confirm(
        "Bạn có chắc chắn muốn hủy liên kết tài khoản này khỏi thành viên không? Tài khoản sẽ không còn thấy cây gia phả.",
      )
    )
      return;
    setIsSubmitting(true);
    try {
      const result = await unassignPersonAccount(personId);

      if (result?.error) {
        showNotification(result.error, "error");
        return;
      }

      setLinkedAccount(null);
      showNotification("Đã hủy liên kết tài khoản thành công.", "success");
    } catch (error: unknown) {
      const msg =
        error instanceof Error
          ? error.message
          : "Lỗi không xác định khi hủy liên kết";
      showNotification(msg, "error");
    } finally {
      setIsSubmitting(false);
    }
  };

  return (
    <div className="bg-stone-50 p-5 sm:p-6 rounded-2xl border border-stone-200/80 shadow-sm">
      <AnimatePresence>
        {notification && (
          <motion.div
            initial={{ opacity: 0, y: -20, x: "-50%" }}
            animate={{ opacity: 1, y: 0, x: "-50%" }}
            exit={{ opacity: 0, y: -20, x: "-50%" }}
            className={`fixed top-1/2 left-1/2 z-100 px-6 py-3 rounded-xl shadow-lg border flex items-center gap-3 min-w-[320px] max-w-[90vw] ${
              notification.type === "success"
                ? "bg-emerald-50/90 border-emerald-200 text-emerald-800"
                : notification.type === "error"
                  ? "bg-red-50/90 border-red-200 text-red-800"
                  : "bg-amber-50/90 border-amber-200 text-amber-800"
            }`}
          >
            <p className="text-sm font-medium">{notification.message}</p>
          </motion.div>
        )}
      </AnimatePresence>

      <h3 className="font-bold text-stone-900 mb-4 flex items-center gap-2 text-sm sm:text-base border-b border-stone-200/60 pb-3">
        <span className="bg-amber-100/80 text-amber-700 p-1.5 rounded-lg border border-amber-200/50">
          👤
        </span>
        Tài khoản liên kết
      </h3>

      {linkedAccount ? (
        <LinkedAccountDetails
          account={linkedAccount}
          isSubmitting={isSubmitting}
          onUnassign={handleUnassign}
        />
      ) : (
        <div className="space-y-4">
          <p className="text-sm text-stone-500">
            Thành viên này chưa có tài khoản đăng nhập. Tài khoản được gán sẽ
            chỉ thấy nhánh gia phả của chính mình.
          </p>
          <button
            onClick={() => setIsAssignModalOpen(true)}
            className="btn-primary w-full justify-center"
          >
            <UserPlus className="size-4" />
            Gán tài khoản
          </button>
        </div>
      )}

      {isAssignModalOpen && (
        <AssignAccountModal
          isAdmin={isAdmin}
          isSubmitting={isSubmitting}
          onClose={() => setIsAssignModalOpen(false)}
          onSubmit={handleAssign}
        />
      )}
    </div>
  );
}
