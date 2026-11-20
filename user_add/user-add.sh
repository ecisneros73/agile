#!/bin/bash -xv

# New Linux user creation. Will work on both Debian and Centos distributions #
# Avalanche single user account creation
# Use and test this script with caution in a dev/sandbox environment before using in production
# Make sure all prerequisites and dependencies have been met and all variables have been updated as required.

# Prerequisits:
# This script requires that the new users public key is located in admin accounts home directory
# The permisison for this file may need to be modified using 'chmod +x user-add'

# Variables for the admin user account and private key - modify as needed
# For sudo admin rights set $sudoelev to "yes"
admin="xxxx"
user1="xxxx"
sudoelev="yes"
publickey1="user1.pub"
targetpath="/home/kasm-user"

echo "Create a new user account for $user1"
echo ""
echo ""

# Test to determine if the user account already exists.  If so go to the end of the script
grep "$user1" /etc/passwd
if [ $? -eq 0 ]; then
    echo "The user account already exists!"

else  
	# Test to determine which distro the VM OS is based on
	cat /etc/redhat-release > /home/$admin/$ssh_host.txt
	cat /etc/centos-release >> /home/$admin/$ssh_host.txt
	grep "Linux" /home/$admin/$ssh_host.txt
	if [ $? -eq 0 ]; then
		echo "This VM is based on Centos"
		# Create the new Centos based user account and set the password when prompted
		sudo adduser $user1
		sudo passwd $user1
		
		# Forces the use to change there password on first login
		sudo chage -d 0 $user1


		# Add the new user account to the \"wheel\" users group if the $sudolevel is set to \"yes\"
		if [ $sudoelev == "yes" ]; then
			sudo usermod -aG wheel $user1
		fi
	else
		echo "This VM is based on Debian"
		# Create a new Debian based user account and set the password when prompted
		sudo adduser $user1 --force-badname
		
		# Forces the use to change there password on first login
		sudo chage -d 0 $user1

		# Add the new user account to the \"sudo\" users group if the $sudolevel is set to \"yes\"
		if [ $sudoelev == "yes" ]; then
			sudo usermod -aG sudo $user1
		fi
	fi

	# Create the /home/$user1/.ssh folder and the authorized_keys file
	sudo mkdir /home/$user1/.ssh
	sudo touch /home/$user1/.ssh/authorized_keys

	# Add the new users public key to the /home/$user1/.ssh/authorized_keys file
	sudo cat /home/$admin/$publickey1 | tee /home/$user1/.ssh/authorized_keys

	# Test to confirm the new user account is not already setup as an "AllowUser in the /etc/ssh/sshd_config file
	sudo grep "$user1" /etc/ssh/sshd_config /etc/ssh/sshd_config
	if [ $? -eq 0 ]; then
		echo "The user account is already an \"AllowUser\" in the \"sshd_config\" file!"
	else
		# Add the new usera account to the "AllowUser" setting in the /etc/ssh/sshd_config file
		sudo sed -i "s/AllowUsers $admin/AllowUsers $admin $user1/" /etc/ssh/sshd_config	
	fi

	# Restart the sshd service to enable the new user account to have ssh access
	sudo systemctl restart sshd

	# Set the proper permissions and ownership on the /home/$user1/.ssh folder and the authorized_keys file
	sudo chmod 700 /home/$user1/.ssh
	sudo chmod 600 /home/$user1/.ssh/authorized_keys
	sudo chown -R $user1:$user1 /home/$user1/.ssh
fi

echo ""
echo "Script Execution Complete!"
echo ""
