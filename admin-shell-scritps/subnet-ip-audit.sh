#!/bin/bash

set -euo pipefail

export AWS_PAGER=""

REGION="us-gov-west-1"
VPC_ID="vpc-03904939c265071d1"

echo "===== SUBNET IP UTILIZATION ====="

aws ec2 describe-subnets \
    --region "$REGION" \
    --filters "Name=vpc-id,Values=$VPC_ID" \
    --query 'Subnets[].{
        Name:Tags[?Key==`Name`]|[0].Value,
        SubnetID:SubnetId,
        CIDR:CidrBlock,
        AZ:AvailabilityZone,
        AvailableIPs:AvailableIpAddressCount
    }' \
    --output table

echo ""
echo "===== RESOURCE IP ALLOCATION ====="

aws ec2 describe-network-interfaces \
    --region "$REGION" \
    --filters "Name=vpc-id,Values=$VPC_ID" \
    --query 'NetworkInterfaces[].{
        Subnet:SubnetId,
        ENI:NetworkInterfaceId,
        PrivateIPs:join(`,`,PrivateIpAddresses[].PrivateIpAddress),
        IPCount:length(PrivateIpAddresses),
        Instance:Attachment.InstanceId,
        Type:InterfaceType,
        Resource:Description,
        Status:Status
    }' \
    --output table

echo ""
echo "===== EC2 INSTANCE ALLOCATION ====="

aws ec2 describe-instances \
    --region "$REGION" \
    --filters "Name=vpc-id,Values=$VPC_ID" \
    --query 'Reservations[].Instances[].{
        Name:Tags[?Key==`Name`]|[0].Value,
        Instance:InstanceId,
        PrivateIP:PrivateIpAddress,
        Subnet:SubnetId,
        AZ:Placement.AvailabilityZone,
        State:State.Name
    }' \
    --output table

echo ""
echo "===== END OF REPORT ====="