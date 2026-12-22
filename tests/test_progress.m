#import <Foundation/Foundation.h>
#import "../LCUCProgress.h"
#include <math.h>
static int fails=0;
#define CHECK(c,n) do{if(!(c)){fails++;NSLog(@"FAIL %@",n);}else NSLog(@"ok %@",n);}while(0)
static BOOL closeTo(double a,double b){return fabs(a-b)<0.001;}
int main(){@autoreleasepool{
 CHECK(closeTo(LCUCProgressFraction(0,100,NO),0),@"fraction 0");
 CHECK(closeTo(LCUCProgressFraction(50,100,NO),0.5),@"fraction half");
 CHECK(closeTo(LCUCProgressFraction(100,100,NO),0.99),@"fraction capped 99 before finish");
 CHECK(closeTo(LCUCProgressFraction(200,100,NO),0.99),@"fraction over-total capped");
 CHECK(closeTo(LCUCProgressFraction(100,100,YES),1.0),@"fraction 100 when finished");
 CHECK(closeTo(LCUCProgressFraction(0,0,NO),0),@"fraction zero total");
 CHECK(closeTo(LCUCProgressFraction(0,0,YES),1.0),@"fraction zero total finished");
 CHECK(LCUCProgressETA(0,1000,10,-1)<0,@"eta no sample done=0");
 CHECK(LCUCProgressETA(500,1000,1,-1)<0,@"eta sample too short");
 CHECK(LCUCProgressETA(5,1000,10,-1)<0,@"eta under 1 percent");
 CHECK(closeTo(LCUCProgressETA(500,1000,10,-1),10),@"eta raw rate");
 CHECK(closeTo(LCUCProgressETA(500,1000,10,20),20*0.65+10*0.35),@"eta smoothed");
 CHECK(closeTo(LCUCProgressETA(1000,1000,10,-1),0),@"eta done");
 long long h,m,s;
 LCUCProgressDurationParts(45,&h,&m,&s); CHECK(h==0&&m==0&&s==45,@"duration seconds");
 LCUCProgressDurationParts(125,&h,&m,&s); CHECK(h==0&&m==2&&s==5,@"duration minutes");
 LCUCProgressDurationParts(3725,&h,&m,&s); CHECK(h==1&&m==2&&s==5,@"duration hours");
 LCUCProgressDurationParts(-5,&h,&m,&s); CHECK(h==0&&m==0&&s==0,@"duration negative clamped");
 NSLog(@"progress %@",fails?@"FAIL":@"ALL PASS");
 return fails?1:0;
}}
