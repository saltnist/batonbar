"""Đọc tiến độ render của DaVinci Resolve (chỉ đọc), in mỗi thay đổi thành một dòng JSON."""
import importlib.machinery, importlib.util, json, os, sys, time


def current(project):
    """Trả (id, tên, trạng thái) của job đang render, hoặc None."""
    if project.IsRenderingInProgress():
        for job in project.GetRenderJobList() or []:
            status = project.GetRenderJobStatus(job["JobId"]) or {}
            if status.get("JobStatus") == "Rendering":
                name = job.get("TimelineName") or job.get("RenderJobName") or "Resolve"
                return job["JobId"], name, status
    quick = project.GetRenderWithQuickExportStatus() or {}
    if quick.get("JobStatus") == "Rendering":
        return "quick", "Quick Export", quick
    return None


def outcome(project, job_id):
    if job_id == "quick":
        return project.GetRenderWithQuickExportStatus() or {}
    return project.GetRenderJobStatus(job_id) or {}


def step(project, last, emit):
    """Một lần kiểm tra. `last` là (id, tên) của job lần trước; trả giá trị mới."""
    now = current(project) if project else None
    if now:
        job_id, name, status = now
        emit({"name": name, "percent": int(status.get("CompletionPercentage") or 0),
              "eta": status.get("EstimatedTimeRemainingInMs")})
        return job_id, name
    if last:
        end = outcome(project, last[0]) if project else {}
        if end.get("JobStatus"):
            emit({"name": last[1], "finished": end["JobStatus"], "error": end.get("Error")})
        else:
            emit({})  # đổi project hoặc xóa job: không biết kết quả nên không báo xong
    return None


def main():
    loader = importlib.machinery.ExtensionFileLoader("fusionscript", sys.argv[1])
    api = importlib.util.module_from_spec(importlib.util.spec_from_loader("fusionscript", loader))
    loader.exec_module(api)
    parent, last = os.getppid(), None
    while os.getppid() == parent:
        try:
            resolve = api.scriptapp("Resolve")
            manager = resolve.GetProjectManager() if resolve else None
            last = step(manager.GetCurrentProject() if manager else None, last,
                        lambda m: print(json.dumps(m), flush=True))
        except BrokenPipeError:
            return
        except Exception as e:  # Resolve đang mở/đóng project
            print(e, file=sys.stderr)
        time.sleep(1 if last else 3)


if __name__ == "__main__":
    main()
