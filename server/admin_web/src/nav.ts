import {
  Activity,
  Bug,
  CreditCard,
  Database,
  Gauge,
  Globe,
  Images,
  LayoutDashboard,
  Leaf,
  ListChecks,
  MessagesSquare,
  ScanLine,
  ScrollText,
  ShieldCheck,
  TrendingUp,
  UserSearch,
  type LucideIcon,
} from "lucide-react";
import type { Access } from "./lib/roles";

export type PageKey =
  | "overview"
  | "usage"
  | "scans"
  | "diseases"
  | "geo"
  | "community"
  | "status"
  | "errors"
  | "limits"
  | "training"
  | "subscriptions"
  | "queues"
  | "sharedScans"
  | "member"
  | "audit"
  | "roles";

export interface NavItem {
  key: PageKey;
  label: string;
  icon: LucideIcon;
  allowed: (access: Access) => boolean;
}

export interface NavGroup {
  label: string;
  items: NavItem[];
}

const admin = (access: Access) => access.admin;

export const NAV: NavGroup[] = [
  {
    label: "Insights",
    items: [
      { key: "overview", label: "Overview", icon: LayoutDashboard, allowed: admin },
      { key: "usage", label: "Usage", icon: TrendingUp, allowed: admin },
      { key: "scans", label: "Scans", icon: ScanLine, allowed: admin },
      { key: "diseases", label: "Diseases", icon: Leaf, allowed: admin },
      { key: "geo", label: "Geo", icon: Globe, allowed: admin },
      { key: "community", label: "Community", icon: MessagesSquare, allowed: admin },
    ],
  },
  {
    label: "Operations",
    items: [
      { key: "status", label: "Status", icon: Activity, allowed: admin },
      { key: "errors", label: "Errors", icon: Bug, allowed: admin },
      { key: "limits", label: "Limits", icon: Gauge, allowed: admin },
      { key: "training", label: "Training data", icon: Database, allowed: admin },
      { key: "subscriptions", label: "Subscriptions", icon: CreditCard, allowed: admin },
    ],
  },
  {
    label: "Moderation",
    items: [
      { key: "queues", label: "Queues", icon: ListChecks, allowed: (access) => access.queues.length > 0 },
      { key: "sharedScans", label: "Shared scans", icon: Images, allowed: (access) => access.globalModerator },
      { key: "member", label: "Member", icon: UserSearch, allowed: (access) => access.moderator },
      { key: "audit", label: "Audit log", icon: ScrollText, allowed: admin },
      { key: "roles", label: "Roles", icon: ShieldCheck, allowed: admin },
    ],
  },
];

export function allowedPages(access: Access): PageKey[] {
  return NAV.flatMap((group) => group.items.filter((item) => item.allowed(access)).map((item) => item.key));
}
