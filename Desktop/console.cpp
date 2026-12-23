#include "meter.h"

int main(int argc, char **argv)
{
    QCoreApplication::setOrganizationName("AgentMeter");
    QCoreApplication::setApplicationName("AgentMeterDesktop");
    return runQuery(argc,argv);
}
