// socpower <seconds> <interval_ms>: whole-SoC energy per domain from IOReport's "Energy Model" (no root). Prints watts per interval.
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <string.h>
typedef struct IOReportSubscriptionRef *IOReportSubscriptionRef;
extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
extern IOReportSubscriptionRef IOReportCreateSubscription(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef);
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef, int32_t);
static double tot[8]; static int nk; static const char *keys[8]={"GPU","CPU","DRAM","ANE","ECPU","PCPU","GPU SRAM","DISP"};
int main(int c,char **v){
    int secs=c>1?atoi(v[1]):10, ms=c>2?atoi(v[2]):1000; int quiet=c>3;
    CFDictionaryRef ch=IOReportCopyChannelsInGroup(CFSTR("Energy Model"),NULL,0,0,0);
    CFMutableDictionaryRef m=CFDictionaryCreateMutableCopy(NULL,0,ch), sub=NULL;
    IOReportSubscriptionRef s=IOReportCreateSubscription(NULL,m,&sub,0,NULL);
    CFDictionaryRef a=IOReportCreateSamples(s,sub,NULL); int n=0; double sum[8]={0};
    for(int t=0;t<secs*1000/ms;t++){
        usleep(ms*1000); CFDictionaryRef b=IOReportCreateSamples(s,sub,NULL), d=IOReportCreateSamplesDelta(a,b,NULL); CFRelease(a); a=b;
        CFArrayRef arr=CFDictionaryGetValue(d,CFSTR("IOReportChannels")); double w[8]={0};
        for(CFIndex i=0;i<CFArrayGetCount(arr);i++){ CFDictionaryRef e=CFArrayGetValueAtIndex(arr,i); char name[128],unit[16];
            CFStringGetCString(IOReportChannelGetChannelName(e),name,sizeof name,kCFStringEncodingUTF8);
            CFStringRef u=IOReportChannelGetUnitLabel(e); unit[0]=0; if(u) CFStringGetCString(u,unit,sizeof unit,kCFStringEncodingUTF8);
            double val=(double)IOReportSimpleGetIntegerValue(e,0); double scale=!strcmp(unit,"mJ")?1e-3:!strcmp(unit,"uJ")?1e-6:!strcmp(unit,"nJ")?1e-9:1e-3;
            double watts=val*scale/(ms/1000.);
            if(!strcmp(name,"GPU Energy")) w[0]+=watts;
            else if(strstr(name,"CPU Energy")) w[1]+=watts;
            else if(!strncmp(name,"DRAM",4)) w[2]+=watts;
            else if(!strncmp(name,"ANE",3)) w[3]+=watts;
            else if(strstr(name,"GPU SRAM")) w[6]+=watts;
            else if(!strncmp(name,"DISP",4)) w[7]+=watts;
        }
        CFRelease(d); n++; for(int k=0;k<8;k++) sum[k]+=w[k];
        if(!quiet) printf("GPU %.2f W  CPU %.2f W  DRAM %.2f W\n",w[0],w[1],w[2]);
    }
    printf("avg over %d: GPU %.2f W  CPU %.2f W  DRAM %.2f W  GPU-SRAM %.2f  total %.2f W\n",n,sum[0]/n,sum[1]/n,sum[2]/n,sum[6]/n,(sum[0]+sum[1]+sum[2]+sum[6])/n);
}
