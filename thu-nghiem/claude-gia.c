#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/wait.h>
// claude giả: mỗi dòng stdin "chạy" sinh một hook chờ; in mã thoát khi có con xong
int main(int c,char**v){ int n=atoi(v[2]); setbuf(stdout,0);
 for(int i=0;i<n;i++){ if(!fork()){ int f=open(v[3],O_RDONLY); dup2(f,0); execl(v[1],v[1],"cho",NULL); _exit(9);} usleep(400000);}
 int s; pid_t p; while((p=wait(&s))>0) printf("con %d thoat %d\n",p,WEXITSTATUS(s)); sleep(30); }
