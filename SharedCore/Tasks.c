#ifdef __APPLE__
#include "AgentMeterCore.h"
#include <sys/proc.h>
#include <libproc.h>
#include <unistd.h>
#include <stdio.h>
#include <ctype.h>
#include <sys/resource.h>

bool am_mac_task_counters(int32_t pid, bool include_energy, AMMacTaskCounters *out) {
    if (!out || pid <= 0) return false;
    *out = (AMMacTaskCounters){0};
    // XNU exports the task's CPU energy ledger in nJ. ri_penergy_nj is
    // already included. Never add the counters for reaped children.
#if defined(RUSAGE_INFO_V6) && defined(__arm64__)
    if (include_energy) {
        struct rusage_info_v6 full = {0};
        if (proc_pid_rusage(pid,RUSAGE_INFO_V6,(rusage_info_t *)&full)==0) {
            *out=(AMMacTaskCounters){full.ri_user_time,full.ri_system_time,full.ri_phys_footprint,
                full.ri_diskio_bytesread,full.ri_diskio_byteswritten,
                full.ri_proc_start_abstime,full.ri_proc_exit_abstime,full.ri_energy_nj};
            return true;
        }
    }
#else
    (void)include_energy;
#endif
    struct rusage_info_v2 basic = {0};
    if (proc_pid_rusage(pid,RUSAGE_INFO_V2,(rusage_info_t *)&basic)!=0) return false;
    *out=(AMMacTaskCounters){basic.ri_user_time,basic.ri_system_time,basic.ri_phys_footprint,
        basic.ri_diskio_bytesread,basic.ri_diskio_byteswritten,
        basic.ri_proc_start_abstime,basic.ri_proc_exit_abstime,0};
    return true;
}

// Only inspect stdout/stderr targets of direct children of this user's Claude.
// No arguments, task output, command titles or paths leave this function.
static int metadata(int pid, int parent, struct proc_bsdinfo *b) {
    return pid>0 && proc_pidinfo(pid,PROC_PIDTBSDINFO,0,b,sizeof *b)==sizeof *b
        && b->pbi_uid==getuid() && (!parent || b->pbi_ppid==(unsigned)parent)
        && b->pbi_status!=SZOMB;
}
static int task_id(int pid,const char *sid,char *key) {
    for (int fd=1;fd<=2;fd++) {
        struct vnode_fdinfowithpath v;
        if (proc_pidfdinfo(pid,fd,PROC_PIDFDVNODEPATHINFO,&v,sizeof v)!=sizeof v) continue;
        const char *p = v.pvip.vip_path;
        const char *tail = strrchr(p,'/');
        if (!tail || tail-p < (ptrdiff_t)strlen(sid)+7 || strncmp(tail-6,"/tasks",6)) continue;
        const char *id=tail-6-strlen(sid);
        if (id[-1]!='/' || strncmp(id,sid,strlen(sid))) continue;
        size_t len = strlen(++tail);
        if (len<=7 || len>38 || strcmp(tail+len-7,".output")) continue;
        for (size_t i=0;i<len-7;i++) if (!isalnum((unsigned char)tail[i])) return 0;
        memcpy(key,tail,len-7); key[len-7]=0;
        return 1;
    }
    return 0;
}
static int children(int pid,int *ids,int limit,int *partial) {
    int n=proc_listchildpids(pid,ids,limit*(int)sizeof(int));
    if (n>=limit) { *partial=1; return limit; }
    return n<0 ? 0 : n;
}
static uint64_t birth(const struct proc_bsdinfo *b) {
    return b->pbi_start_tvsec * 1000000ULL + b->pbi_start_tvusec;
}
int am_claude_jobs_snapshot(int root,const char *sid,AMJob *out,int cap,int *partial,uint64_t *ownerBorn) {
    struct proc_bsdinfo b;
    if (!sid || !*sid || strlen(sid)>128 || !metadata(root,0,&b)) return -1;
    const uint64_t ownerStart=birth(&b);
    AMClient owner=am_client(b.pbi_name[0]?b.pbi_name:b.pbi_comm);
    if (!owner.provider || strcmp(owner.provider,"Claude")) return -1;
    int ids[256],count=0, budget=1024;
    int n=children(root,ids,256,partial);
    for (int i=0;i<n;i++) {
        AMJob job={0};
        if (!metadata(ids[i],root,&b) || !task_id(ids[i],sid,job.key)) continue;
        job.pid=ids[i]; job.start=b.pbi_start_tvsec; job.born=birth(&b);
        if (job.born<ownerStart || !metadata(ids[i],root,&b) || birth(&b)!=job.born) {
            *partial=1;
            continue;
        }
        int queue[128]={ids[i]},parents[128]={root},end=1;
        for (int j=0;j<end;j++) {
            if (--budget<0) { *partial=1; break; }
            if (!metadata(queue[j],parents[j],&b)) continue;
            AMClient c=am_client(b.pbi_name[0]?b.pbi_name:b.pbi_comm);
            if (c.provider && !strcmp(c.role,"client")) {
                if (!strcmp(c.provider,"Codex")) job.tools|=1;
                else if (!strcmp(c.provider,"Antigravity")) job.tools|=2;
                else if (!strcmp(c.provider,"Claude")) job.tools|=4;
                else job.tools|=8;
            }
            if (end==128) { *partial=1; continue; }
            int added=children(queue[j],queue+end,128-end,partial);
            for(int k=0;k<added;k++) parents[end++]=queue[j];
        }
        int k=0;
        while(k<count && strcmp(out[k].key,job.key)) k++;
        if (k<count) out[k].tools|=job.tools;
        else if (count<cap) out[count++]=job;
        else *partial=1;
    }
    // An owner that exited or was replaced during inspection cannot bind the jobs.
    if (!metadata(root,0,&b) || birth(&b)!=ownerStart) return -1;
    if (ownerBorn) *ownerBorn=ownerStart;
    return count;
}
int am_claude_jobs(int root,const char *sid,AMJob *out,int cap,int *partial) {
    return am_claude_jobs_snapshot(root,sid,out,cap,partial,NULL);
}
#endif
