import { Sprout } from "lucide-react";
import { EmptyState, PageHeader } from "../ui/layout";

/** A page whose metrics are not decided yet: it says so and shows no numbers. */
export function PendingPage({ title }: { title: string }) {
  return (
    <>
      <PageHeader title={title} />
      <PendingMetrics />
    </>
  );
}

export function PendingMetrics() {
  return (
    <EmptyState
      icon={Sprout}
      title="Metrics are being defined"
      text="This page fills in once the set of metrics is agreed. Nothing is shown until the numbers are real."
    />
  );
}
