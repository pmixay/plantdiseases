import { FileSearch, UserRound, UserSearch } from "lucide-react";
import type { Go } from "../App";
import type { AuthorRef } from "../api/types";
import type { Access } from "../lib/roles";
import { words } from "../lib/format";
import { IconButton, Select } from "../ui/controls";

export const REASONS = [
  "spam",
  "harassment",
  "dangerous_advice",
  "off_topic",
  "inappropriate_image",
  "privacy",
  "duplicate",
  "other_rules",
] as const;

export type Reason = (typeof REASONS)[number] | "";

/** Reason picker. The empty choice is the default and is sent as null. */
export function ReasonSelect({ value, onChange, emptyLabel = "No reason" }: { value: Reason; onChange: (value: Reason) => void; emptyLabel?: string }) {
  return (
    <Select<Reason>
      value={value}
      options={["", ...REASONS]}
      onChange={onChange}
      labelOf={(reason) => (reason ? words(reason) : emptyLabel)}
    />
  );
}

/** The author's nickname; staff who may look members up get a way to. */
export function Author({ author, access, go }: { author: AuthorRef | null | undefined; access: Access; go: Go }) {
  const token = author?.author_token;
  if (!author || !token) return null;
  const name = author.nickname || "Member";
  return (
    <span className="author">
      <UserRound size={15} aria-hidden="true" />
      <span className="author-name">{name}</span>
      {access.moderator ? (
        <IconButton icon={UserSearch} label="Open member" className="icon-btn-small" onClick={() => go.member(token)} />
      ) : null}
    </span>
  );
}

export function OpenPost({ postId, go }: { postId: string | null | undefined; go: Go }) {
  if (!postId) return null;
  return <IconButton icon={FileSearch} label="Open post" onClick={() => go.post(postId)} />;
}
