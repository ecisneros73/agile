#!/bin/bash -xv

# This script will add a single user account on multiple hosts listed in the "/home/kasm-user/hostlist" file #
# Use and test this script with caution in a dev/sandbox environment before using in production
# Make sure all prerequisites and dependencies have been met and all variables have been updated as required.

# Prerequisits:
    # This script will only run if the admin account private key is on the kasm and the account does not require a password for sudo priviledges
    # Copy the admin account private key to the "/home/kasm-user/tmp" directory
    # Change permissions on the "/home/kasm-user/tmp" file using 'chmod 400 /home/kasm-user/tmp'
    # The script requires a list of host to be included in the "/home/kasm-user/hostlist" file
    # Some of the paths listed in this script were configured to run from the kasm-user home directory

# Variables for the admin user account and private key, user account name, user public key and the user creation script name - modify as needed
admin="xxxx"
adminprivatekey="tmp"
user1="xxxx"
publickey1="user1.pub"
adduserscriptname="user-add.sh"

for ssh_host in $(cat /home/kasm-user/hostlist)
    do
        echo $ssh_host
        ssh -i $adminprivatekey $admin@$ssh_host "sudo grep "$user1" /etc/passwd"
        if [ $? -eq 0 ]; then
            echo "The user account already exists!"
        else
            scp -o StrictHostKeyChecking=no -i $adminprivatekey /home/kasm-user/$adduserscriptname $admin@$ssh_host:/home/$admin/$adduserscriptname
            ssh -i $adminprivatekey $admin@$ssh_host "sudo chmod +x /home/$admin/$adduserscriptname"
            scp -i $adminprivatekey /home/kasm-user/$publickey1 $admin@$ssh_host:/home/$admin/$publickey1
            ssh -i $adminprivatekey $admin@$ssh_host "sudo /home/$admin/$adduserscriptname"
            ssh -i $adminprivatekey $admin@$ssh_host "sudo rm /home/$admin/$adduserscriptname"
            ssh -i $adminprivatekey $admin@$ssh_host "sudo rm /home/$admin/$publickey1"
        fi
done

echo ""
echo "Done creating user on $ssh_host"
echo "Script Execution Complete!"
echo ""
