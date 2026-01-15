# frozen_string_literal: true

require 'puppet/resource_api/simple_provider'

# Implementation for the networkmanager_connection type using the Resource API.
# This provider interacts with NetworkManager via the `nmcli` command-line tool.
# It supports fetching, creating, updating, and deleting NetworkManager connections.
#
class Puppet::Provider::NetworkmanagerConnection::NetworkmanagerConnection < Puppet::ResourceApi::SimpleProvider
  # The `get` method retrieves the current state of NetworkManager connections.
  # It is called by Puppet to determine the "is" state of resources.
  #
  # @param context [Puppet::ResourceApi::BaseContext] The context for logging and debugging.
  # @param name [Array<String>, String, nil] The name(s) of the connection(s) to fetch. If empty, fetches all connections.
  # @return [Array<Hash>] An array of hashes representing the current state of connections.
  #
  def get(context, name)
    context.debug("Fetching NetworkManager connections for name: #{name.inspect}")

    # Fetch all connections if no specific name is provided, otherwise fetch the specific connection.
    connections = if name.empty?
                    list_connections.map { |connection| fetch_connection_data(connection) }
                  elsif name.is_a?(Array)
                    name.map{ |connection| fetch_connection_data(connection) }
                  else
                    [fetch_connection_data(name)]
                  end

    # Remove any nil entries (e.g., if a connection fetch failed).
    connections.compact
  rescue Puppet::ExecutionFailure => e
    # Log an error if the `nmcli` command fails.
    context.err("Error listing NetworkManager connections: #{e}")
    []
  end
  
  # The `create` method creates a new NetworkManager connection.
  # It is called by Puppet to create a new resource.
  #
  # @param context [Puppet::ResourceApi::BaseContext] The context for logging and debugging.
  # @param name [String] The name of the connection to create.
  # @param should [Hash] Parameters of the new connection.
  #  
  # example nmcli call from nm-docs:
  #   nmcli con add con-name my-con-em1 ifname em1 type ethernet ip4 192.168.100.100/24 gw4 192.168.100.1 ip4 1.2.3.4 ip6 abbe::cafe
  def create(context, name, should)
    context.debug("Creating NetworkManager connections for name: #{name.inspect}")
    
    params = [ 'connection', 'add', 'con-name', name ] + get_parameter_array([], should)
      
    nmcli(*params)
    nmcli('connection', 'up', name) unless should['define_only']
  rescue Puppet::ExecutionFailure => e
    # Log an error if the `nmcli` command fails.
    context.err("Error creating NetworkManager connections: #{e}")
    []
  end
  
  # The `update` method modifies an existing new NetworkManager connection.
  # It is called by Puppet to update a resource.
  #
  # @param context [Puppet::ResourceApi::BaseContext] The context for logging and debugging.
  # @param name [String] The name of the connection to update.
  # @param should [Hash] Desired state of the ressource.
  #
  # If the given connection exists, but is not managed by NetworkManager,
  # it will be migrated to NetworkManager using "nmcli con migrate", if should[:migrate] is yes
  #  
  # example nmcli call from nm-docs:
  #   overwrite resolvers
  #     nmcli -t connection modify 'System eth0' ipv4.dns '1.1.1.1'
  #   add resolver
  #     nmcli -t connection modify 'System eth0' +ipv4.dns '1.1.1.1'
  #   remove resolver
  #     nmcli -t connection modify 'System eth0' -ipv4.dns '1.1.1.1'
  #   handle migrate (import settings from networking-scripts)
  #     nmcli -t  connection migrate 'System eth0'
  def update(context, name, should)
    context.debug("Updating NetworkManager connections for name: #{name.inspect}")
    
    config_names=nmcli('-t', '-f', 'name,filename', 'connection', 'show').split("\n").map(&:strip).map{ |c| c.split(':',2) }.to_h
    if config_names[name].nil? or not config_names[name].match?(/\.nmconnection$/)
      case should[:migrate]
      when 'yes'
        config_names=nmcli('-t', '-f', 'name,filename', 'connection', 'show').split("\n").map(&:strip).map{ |c| c.split(':',2) }.to_h
        nmcli('connection','migrate',name)
      when 'skip'
        context.notice("Skipping NetworkManager connection #{name.inspect} - connection needs to be migrated first - set \"migrate\" to \"yes\"")
        return
      when 'fail'
        context.err("Cannot update NetworkManager connection #{name.inspect} - connection needs to be migrated first - set \"migrate\" to \"yes\"")
        return
      end
    end

    is = fetch_connection_data(name)
    params = [ 'connection', 'modify' ]
    if is[:uuid].nil? or is[:uuid].empty?
      params.append(name)
    else
      params.append(is[:uuid])
    end
    params.append(*get_parameter_array(is, should))

    nmcli(*params)
    
    # apply changes with:
    # nmcli connection down 'System eth0'; nmcli connection up 'System eth0'
    # or use reapply:
    # nmcli connection reapply ifname
    unless should[:define_only]
      if should[:reapply] and should[:device]
        nmcli('connection', 'reapply', should[:device])
      else
        nmcli('connection', 'down', name)
        nmcli('connection', 'up', name)
      end
    end
  rescue Puppet::ExecutionFailure => e
    # Log an error if the `nmcli` command fails.
    context.err("Error updating NetworkManager connections: #{e}")
    []
  end
  
  def delete(context, name)
    context.debug("Creating NetworkManager connections for name: #{name.inspect}")

    nmcli('connection', 'delete', name)
  rescue Puppet::ExecutionFailure => e
    # Log an error if the `nmcli` command fails.
    context.err("Error deleting NetworkManager connections: #{e}")
    []
  end

  private
  
  # Create an array of parameters for "nmcli connection create" or "nmcli connection modify"
  #
  # @param is [Hash] Current state of the connection, pass an empty array for a new connection
  # @param should [Hash] Desired state of the connection
  # @return [Array] An array that can be appended to the nmcli command.
  #
  # note:
  #   when "is" is an empty array (for new connections)
  #   is[:parameter] returns nil, so "unless is[:parameter] == should[:parameter]" 
  #   is effectivly equal to "unless should[:parameter].nil?"
  def get_parameter_array(is, should)
    mappings = {
      :type           => 'connection.type',
      :device         => 'connection.interface-name',
      :autoconnect    => 'connection.autoconnect',
      :ipv4_method    => 'ipv4.method',
      :ipv4_gateway   => 'ipv4.gateway',
      :ipv4_addresses => 'ipv4.addresses',
      :ipv4_dns       => 'ipv4.dns',
      :ipv6_method    => 'ipv6.method',
      :ipv6_gateway   => 'ipv6.gateway',
      :ipv6_addresses => 'ipv6.addresses',
      :ipv6_dns       => 'ipv6.dns',
    }  
    params = []
    [ :type, :device, :autoconnect, :ipv4_method, :ipv6_method ].each { |p| params.append(mappings[p], should[p]) unless is[p] == should[p] }
    if should[:ipv4_method]=='manual'
      [ :ipv4_addresses, :ipv4_dns ].each { |p| params.append(mappings[p], should[p].join(',')) unless is[p] == should[p] }
      [ :ipv4_gateway ].each { |p| params.append(mappings[p], should[p]) unless is[p] == should[p] }
    end
    if should[:ipv6_method]=='manual'
      [ :ipv6_addresses, :ipv6_dns ].each { |p| params.append(mappings[p], should[p].join(',')) unless is[p] == should[p] }
      [ :ipv6_gateway ].each { |p| params.append(mappings[p], should[p]) unless is[p] == should[p] }
    end
    
    params
  end

  # Lists all available NetworkManager connections by name.
  # This method executes the `nmcli connection show` command.
  #
  # @return [Array<String>] An array of connection names.
  #
  # Example:
  # Real-world command: `nmcli -t -f name connection show`
  # Output:
  #   ["Wired connection 1", "Home WiFi", "VPN Connection"]
  #
  def list_connections
    nmcli('-t', '-f', 'name', 'connection', 'show').split("\n").map(&:strip)
  end

  # Fetches detailed information about a specific NetworkManager connection.
  # This method executes the `nmcli connection show <connection>` command.
  #
  # @param connection [String] The name of the connection to fetch.
  # @return [Hash] A hash representing the connection's properties.
  #
  # Example:
  # Real-world command: `nmcli -t connection show "Home WiFi"`
  # Output:
  #   GENERAL.STATE:activated
  #   connection.type:wifi
  #   connection.interface-name:wlan0
  #   ipv4.method:auto
  #   IP4.ADDRESS[1]:192.168.1.100/24
  #   IP4.DNS[1]:8.8.8.8
  #   connection.uuid:123e4567-e89b-12d3-a456-426614174000
  #
  def fetch_connection_data(connection)
    # Execute the `nmcli` command to fetch connection details.
    data = nmcli('-t', 'connection', 'show', connection).split("\n").map(&:strip)

    # Convert the output into a hash of key-value pairs.
    # Empty values are converted to `nil`.
    data = data.map { |item| item.split(':', 2).map { |v| v.strip.empty? ? nil : v.strip } }.select { |v| not v.empty? }.to_h

    # Return a structured hash representing the connection's properties.
    {
      ensure: 'present',
      name: connection,
      type: data['connection.type'],
      device: data['connection.interface-name'],
      ipv4_method: data['ipv4.method'],
      ipv4_addresses: get_array_data(data, 'IP4.ADDRESS'),
      ipv4_dns: get_array_data(data, 'IP4.DNS'),
      ipv4_gateway: data['IP4.GATEWAY'],
      ipv6_method: data['ipv6.method'],
      ipv6_addresses: get_array_data(data, 'IP6.ADDRESS'),
      ipv6_dns: get_array_data(data, 'IP6.DNS'),
      ipv6_gateway: data['IP6.GATEWAY'],
      autoconnect: get_bool_data(data['connection.autoconnect']),
      general_state: (data['GENERAL.STATE'] || 'unknown').downcase,
      uuid: data['connection.uuid'],
    }
  rescue Puppet::ExecutionFailure
    # Return `nil` if the `nmcli` command fails for this connection.
    nil
  end

  # Extracts multiple values (e.g., IP addresses or DNS servers) from the `nmcli` output.
  # This method handles fields like `IP4.ADDRESS[1]`, `IP4.ADDRESS[2]`, etc.
  #
  # @param data [Hash] The hash of connection properties.
  # @param keyname [String] The prefix to filter keys (e.g., "IP4.ADDRESS").
  # @return [Array<String>, nil] An array of values, or `nil` if no values are found.
  #
  # Example:
  # Input:
  #   data = {
  #     "IP4.ADDRESS[1]" => "192.168.1.100/24",
  #     "IP4.ADDRESS[2]" => "192.168.1.101/24"
  #   }
  #   prefix = "IP4.ADDRESS"
  # Output:
  #   ["192.168.1.100/24", "192.168.1.101/24"]
  #
  def get_array_data(data, keyname)
    results = data.select { |key, _| key.match?(/^#{Regexp.escape(keyname)}(\[\d+\])?$/) }.values
    results.empty? ? nil : results
  end
  
  # Convert values to boolean
  #
  # @param data [Any] The value to convert
  # @return [Boolean] The boolean equivalent of data
  
  # true, 'true', 'yes' and 1 are converted to true,
  # anything else is false
  def get_bool_data(data)
    [true, 'true', 'yes', 1].include?(data)
  end

  # Executes the `nmcli` command with the specified arguments.
  # This method uses Puppet's `Puppet::Util::Execution.execute` to run the command.
  #
  # @param args [Array<String>] The arguments to pass to `nmcli`.
  # @return [String] The output of the command.
  #
  def nmcli(*args)
    Puppet::Util::Execution.execute(['/usr/bin/nmcli'] + args)
  end
end
