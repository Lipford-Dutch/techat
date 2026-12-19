package session

import (
	"fmt"
	"os"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// start suspends the child until it belongs to a kill-on-close job. Otherwise
// an agent can spawn an untracked grandchild before assignment.
func (p *Proc) start() error {
	cmd := p.cmd
	job, err := windows.CreateJobObject(nil, nil)
	if err != nil {
		return err
	}

	stop := sync.OnceFunc(func() { windows.CloseHandle(job) })
	var info windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION
	info.BasicLimitInformation.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	if _, err = windows.SetInformationJobObject(job, windows.JobObjectExtendedLimitInformation, uintptr(unsafe.Pointer(&info)), uint32(unsafe.Sizeof(info))); err != nil {
		stop()
		return err
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: windows.CREATE_SUSPENDED, HideWindow: true}
	if err = cmd.Start(); err != nil {
		stop()
		return err
	}
	if err = attach(job, uint32(cmd.Process.Pid)); err != nil {
		stop()
		cmd.Process.Kill()
		cmd.Wait()
		return fmt.Errorf("attach suspended process to Windows job: %w", err)
	}
	p.closeJob = stop
	return nil
}

func attach(job windows.Handle, pid uint32) error {
	p, err := windows.OpenProcess(windows.PROCESS_SET_QUOTA|windows.PROCESS_TERMINATE, false, pid)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(p)
	if err = windows.AssignProcessToJobObject(job, p); err != nil {
		return err
	}
	// os/exec closed the primary thread handle. The suspended process has
	// exactly one thread, which we can reopen by ID.
	snapshot, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPTHREAD, 0)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(snapshot)
	var entry windows.ThreadEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	for err = windows.Thread32First(snapshot, &entry); err == nil; err = windows.Thread32Next(snapshot, &entry) {
		if entry.OwnerProcessID != pid {
			continue
		}
		thread, err := windows.OpenThread(windows.THREAD_SUSPEND_RESUME, false, entry.ThreadID)
		if err != nil {
			return err
		}
		defer windows.CloseHandle(thread)
		_, err = windows.ResumeThread(thread)
		return err
	}
	return err
}

func (p *Proc) Stop(_ time.Duration) {
	p.closeJob()
	<-p.done
}

// Wait closes the job as soon as the leader exits.
func (p *Proc) Cleanup(_ time.Duration) { <-p.done }

func exitStatus(ps *os.ProcessState) int {
	if ps == nil {
		return ExitCannotRun
	}
	return ps.ExitCode()
}
