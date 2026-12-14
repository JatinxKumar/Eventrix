import { createFileRoute, Outlet, useRouterState } from "@tanstack/react-router";
import { LayoutDashboard, Calendar, Users, UserCheck, BarChart3, Settings } from "lucide-react";
import { DashboardShell, type DashboardNavItem } from "../../components/DashboardShell";

export const Route = createFileRoute("/dashboard/admin")({
  component: AdminLayout,
});

function AdminLayout() {
  const pathname = useRouterState({ select: (s) => s.location.pathname });

  const adminNav: DashboardNavItem[] = [
    {
      label: "Overview",
      icon: LayoutDashboard,
      to: "/dashboard/admin",
      active: pathname === "/dashboard/admin" || pathname === "/dashboard/admin/",
    },
    {
      label: "Events",
      icon: Calendar,
      to: "/dashboard/admin/events",
      active: pathname.startsWith("/dashboard/admin/events"),
    },
    {
      label: "Organizing Teams",
      icon: Users,
      to: "/dashboard/admin/organizers",
      active: pathname.startsWith("/dashboard/admin/organizers"),
    },
    { label: "Participants", icon: Users, to: "/dashboard/admin/participants" },
    { label: "Analytics", icon: BarChart3, to: "/dashboard/admin/analytics" },
    { label: "Settings", icon: Settings, to: "/dashboard/admin/settings" },
  ];

  return (
    <DashboardShell requiredRole="admin" workspaceName="Admin Workspace" navItems={adminNav}>
      <Outlet />
    </DashboardShell>
  );
}
